import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import { ModLoaderType } from '../mod/ModModels';
import { RendererBackend } from '../runtime/RuntimeModels';
import {
  GameInstance,
  IGameRepository,
  LibraryEntry,
  MinecraftVersionJson,
  VersionArgumentsInfo,
  VersionIsolationMode,
  VersionSettings
} from './GameModels';

const DEFAULT_MAX_MEMORY_MB: number = 2048;
const DEFAULT_MIN_MEMORY_MB: number = 512;
const DEFAULT_JAVA_RUNTIME_ID: string = 'auto';
const DEFAULT_RENDERER: RendererBackend = RendererBackend.MOBILE_GLUES;

interface RawVersionSettings {
  versionId?: string;
  isolationMode?: string;
  maxMemoryMb?: number;
  minMemoryMb?: number;
  javaRuntimeId?: string;
  renderer?: string;
  extraJvmArgs?: string[];
  extraGameArgs?: string[];
  resolutionScale?: number;
  fullscreen?: boolean;
  notes?: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Standard .minecraft layout and version instance repository.
 *
 * Layout:
 *   <base>/versions/<id>/<id>.json
 *   <base>/versions/<id>/<id>.jar
 *   <base>/libraries/
 *   <base>/assets/
 *   <base>/mods/
 *   <base>/hmcl_version_configs/<id>.json
 */
export class GameRepository implements IGameRepository {
  private readonly baseDir: string;

  public constructor(minecraftDir: string) {
    const trimmed: string = minecraftDir.trim();
    this.baseDir = trimmed.length > 0 ? PathUtils.normalize(trimmed) : '.';
  }

  public getBaseDir(): string {
    return this.baseDir;
  }

  public getVersionsDir(): string {
    return PathUtils.join(this.baseDir, 'versions');
  }

  public getLibrariesDir(): string {
    return PathUtils.join(this.baseDir, 'libraries');
  }

  public getAssetsDir(): string {
    return PathUtils.join(this.baseDir, 'assets');
  }

  public getModsDir(): string {
    return PathUtils.join(this.baseDir, 'mods');
  }

  public getVersionConfigsDir(): string {
    return PathUtils.join(this.baseDir, 'hmcl_version_configs');
  }

  public getVersionDir(versionId: string): string {
    return PathUtils.join(this.getVersionsDir(), versionId);
  }

  public getVersionJsonPath(versionId: string): string {
    return PathUtils.join(this.getVersionDir(versionId), versionId + '.json');
  }

  public getVersionJarPath(versionId: string): string {
    return PathUtils.join(this.getVersionDir(versionId), versionId + '.jar');
  }

  public getVersionSettingsPath(versionId: string): string {
    return PathUtils.join(this.getVersionConfigsDir(), versionId + '.json');
  }

  public async ensureDirectoryLayout(): Promise<void> {
    const dirs: string[] = [
      this.baseDir,
      this.getVersionsDir(),
      this.getLibrariesDir(),
      this.getAssetsDir(),
      PathUtils.join(this.getAssetsDir(), 'indexes'),
      PathUtils.join(this.getAssetsDir(), 'objects'),
      this.getModsDir(),
      this.getVersionConfigsDir()
    ];
    for (const dir of dirs) {
      const result: CoreResult<boolean> = await FileSystemHelper.ensureDir(dir);
      if (!result.ok) {
        HmclLogger.getInstance().error(
          'GameRepository',
          `创建目录失败: ${dir} (${GameRepository.errorText(result)})`
        );
      }
    }
  }

  public async listInstances(): Promise<GameInstance[]> {
    const versionsDir: string = this.getVersionsDir();
    if (!FileSystemHelper.isDirectorySync(versionsDir)) {
      return [];
    }
    const listResult: CoreResult<string[]> =
      await FileSystemHelper.listDir(versionsDir);
    if (!listResult.ok || listResult.data === undefined) {
      HmclLogger.getInstance().error(
        'GameRepository',
        `读取版本目录失败: ${GameRepository.errorText(listResult)}`
      );
      return [];
    }
    const instances: GameInstance[] = [];
    for (const name of listResult.data) {
      if (!GameRepository.isSafeId(name)) {
        continue;
      }
      if (!FileSystemHelper.isDirectorySync(PathUtils.join(versionsDir, name))) {
        continue;
      }
      const instance: GameInstance | undefined = await this.buildInstance(name);
      if (instance !== undefined) {
        instances.push(instance);
      }
    }
    instances.sort((a: GameInstance, b: GameInstance): number => {
      if (a.id < b.id) {
        return -1;
      }
      if (a.id > b.id) {
        return 1;
      }
      return 0;
    });
    return instances;
  }

  public async getInstance(versionId: string): Promise<GameInstance | undefined> {
    if (!GameRepository.isSafeId(versionId)) {
      return undefined;
    }
    if (!FileSystemHelper.isFileSync(this.getVersionJsonPath(versionId))) {
      return undefined;
    }
    return await this.buildInstance(versionId);
  }

  /**
   * Load and recursively merge a version JSON with its inheritsFrom chain.
   * Child libraries are placed before parent libraries and override parent
   * entries with the same group:artifact[:classifier] key. Arguments are
   * appended parent-first then child. Child mainClass wins.
   */
  public async loadMergedVersionJson(versionId: string): Promise<CoreResult<MinecraftVersionJson>> {
    if (!GameRepository.isSafeId(versionId)) {
      return ResultFactory.failure<MinecraftVersionJson>(
        'VERSION_INVALID_ID',
        `版本 ID 非法: ${versionId}`
      );
    }
    const chain: MinecraftVersionJson[] = [];
    const visited: string[] = [];
    let currentId: string = versionId;
    while (true) {
      if (visited.indexOf(currentId) >= 0) {
        return ResultFactory.failure<MinecraftVersionJson>(
          'VERSION_INHERITANCE_CYCLE',
          `版本继承关系存在循环: ${visited.join(' -> ')} -> ${currentId}`
        );
      }
      visited.push(currentId);
      if (!GameRepository.isSafeId(currentId)) {
        return ResultFactory.failure<MinecraftVersionJson>(
          'VERSION_INVALID_PARENT_ID',
          `版本 ${versionId} 的 inheritsFrom 非法: ${currentId}`
        );
      }
      const jsonPath: string = this.getVersionJsonPath(currentId);
      if (!FileSystemHelper.isFileSync(jsonPath)) {
        if (chain.length === 0) {
          return ResultFactory.failure<MinecraftVersionJson>(
            'VERSION_JSON_NOT_FOUND',
            `未找到版本 JSON: ${jsonPath}`
          );
        }
        return ResultFactory.failure<MinecraftVersionJson>(
          'VERSION_PARENT_JSON_NOT_FOUND',
          `未找到父版本 JSON: ${jsonPath}`
        );
      }
      const readResult: CoreResult<string> = await FileSystemHelper.readText(jsonPath);
      if (!readResult.ok || readResult.data === undefined) {
        return GameRepository.copyFailure<MinecraftVersionJson>(
          readResult,
          'VERSION_JSON_READ_FAILED',
          `读取版本 JSON 失败: ${jsonPath}`
        );
      }
      let parsed: MinecraftVersionJson;
      try {
        parsed = JSON.parse(readResult.data) as MinecraftVersionJson;
      } catch (error) {
        return ResultFactory.failure<MinecraftVersionJson>(
          'VERSION_JSON_PARSE_FAILED',
          `版本 JSON 解析失败: ${jsonPath}`,
          GameRepository.describeError(error as Object)
        );
      }
      if (parsed === undefined || parsed === null) {
        return ResultFactory.failure<MinecraftVersionJson>(
          'VERSION_JSON_PARSE_FAILED',
          `版本 JSON 为空: ${jsonPath}`
        );
      }
      chain.push(parsed);
      const parentId: string =
        parsed.inheritsFrom !== undefined ? parsed.inheritsFrom.trim() : '';
      if (parentId.length === 0) {
        break;
      }
      currentId = parentId;
    }

    const rootIndex: number = chain.length - 1;
    let merged: MinecraftVersionJson =
      GameRepository.normalizeVersionJson(chain[rootIndex], currentId);
    for (let i = rootIndex - 1; i >= 0; i--) {
      const childNormalized: MinecraftVersionJson =
        GameRepository.normalizeVersionJson(chain[i], versionId);
      merged = GameRepository.mergeChildWithParent(childNormalized, merged);
    }
    merged.id = versionId;
    return ResultFactory.success<MinecraftVersionJson>(merged);
  }

  /**
   * Persist per-version settings under hmcl_version_configs/<id>.json.
   */
  public async saveVersionSettings(settings: VersionSettings): Promise<void> {
    if (!GameRepository.isSafeId(settings.versionId)) {
      HmclLogger.getInstance().error(
        'GameRepository',
        `拒绝保存非法版本 ID 的设置: ${settings.versionId}`
      );
      return;
    }
    const normalized: VersionSettings =
      this.normalizeSettings(settings, settings.versionId);
    const configDir: string = this.getVersionConfigsDir();
    const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(configDir);
    if (!dirResult.ok) {
      HmclLogger.getInstance().error(
        'GameRepository',
        `创建版本配置目录失败: ${GameRepository.errorText(dirResult)}`
      );
      return;
    }
    const targetPath: string = this.getVersionSettingsPath(settings.versionId);
    const tempPath: string = targetPath + '.tmp';
    const writeResult: CoreResult<boolean> =
      await FileSystemHelper.writeText(tempPath, JSON.stringify(normalized));
    if (!writeResult.ok) {
      HmclLogger.getInstance().error(
        'GameRepository',
        `写入版本设置失败: ${GameRepository.errorText(writeResult)}`
      );
      await FileSystemHelper.removeRecursive(tempPath);
      return;
    }
    const moveResult: CoreResult<boolean> =
      await FileSystemHelper.moveFile(tempPath, targetPath, true);
    if (!moveResult.ok) {
      HmclLogger.getInstance().error(
        'GameRepository',
        `提交版本设置失败: ${GameRepository.errorText(moveResult)}`
      );
      await FileSystemHelper.removeRecursive(tempPath);
    }
  }

  /**
   * Load persisted settings for a version (or defaults when absent/corrupt).
   */
  public async getVersionSettings(versionId: string): Promise<VersionSettings> {
    const defaults: VersionSettings = this.createDefaultSettings(versionId);
    if (!GameRepository.isSafeId(versionId)) {
      return defaults;
    }
    const settingsPath: string = this.getVersionSettingsPath(versionId);
    if (!FileSystemHelper.isFileSync(settingsPath)) {
      return defaults;
    }
    const readResult: CoreResult<string> = await FileSystemHelper.readText(settingsPath);
    if (!readResult.ok || readResult.data === undefined) {
      HmclLogger.getInstance().warn(
        'GameRepository',
        `读取版本设置失败，使用默认值: ${versionId}`
      );
      return defaults;
    }
    let raw: RawVersionSettings;
    try {
      raw = JSON.parse(readResult.data) as RawVersionSettings;
    } catch (error) {
      HmclLogger.getInstance().warn(
        'GameRepository',
        `版本设置 JSON 解析失败，使用默认值: ${versionId}`
      );
      return defaults;
    }
    if (raw === undefined || raw === null) {
      return defaults;
    }
    return this.normalizeRawSettings(raw, versionId);
  }

  /**
   * Safely remove a version directory and its persisted settings.
   */
  public async deleteInstance(versionId: string): Promise<CoreResult<boolean>> {
    if (!GameRepository.isSafeId(versionId)) {
      return ResultFactory.failure<boolean>(
        'VERSION_INVALID_ID',
        `版本 ID 非法: ${versionId}`
      );
    }
    const versionsDir: string = this.getVersionsDir();
    const versionDir: string = this.getVersionDir(versionId);
    if (!PathUtils.isWithin(versionsDir, versionDir) ||
      PathUtils.normalize(versionDir) === PathUtils.normalize(versionsDir)) {
      return ResultFactory.failure<boolean>(
        'VERSION_UNSAFE_PATH',
        `拒绝删除不安全的版本路径: ${versionId}`
      );
    }
    const settingsPath: string = this.getVersionSettingsPath(versionId);
    if (!FileSystemHelper.existsSync(versionDir)) {
      if (FileSystemHelper.isFileSync(settingsPath)) {
        await FileSystemHelper.removeRecursive(settingsPath);
      }
      return ResultFactory.success<boolean>(false);
    }
    const removeResult: CoreResult<boolean> =
      await FileSystemHelper.removeRecursive(versionDir);
    if (!removeResult.ok) {
      return GameRepository.copyFailure<boolean>(
        removeResult,
        'VERSION_DELETE_FAILED',
        `删除版本目录失败: ${versionId}`
      );
    }
    if (FileSystemHelper.existsSync(settingsPath)) {
      const settingsResult: CoreResult<boolean> =
        await FileSystemHelper.removeRecursive(settingsPath);
      if (!settingsResult.ok) {
        HmclLogger.getInstance().warn(
          'GameRepository',
          `删除版本设置文件失败: ${settingsPath}`
        );
      }
    }
    return ResultFactory.success<boolean>(removeResult.data === true);
  }

  // ---------------------------------------------------------------------------
  // Instance detection helpers
  // ---------------------------------------------------------------------------

  private async buildInstance(versionId: string): Promise<GameInstance | undefined> {
    if (!GameRepository.isSafeId(versionId)) {
      return undefined;
    }
    const versionDir: string = this.getVersionDir(versionId);
    const jsonPath: string = this.getVersionJsonPath(versionId);
    if (!FileSystemHelper.isFileSync(jsonPath)) {
      return undefined;
    }
    const readResult: CoreResult<string> = await FileSystemHelper.readText(jsonPath);
    if (!readResult.ok || readResult.data === undefined) {
      HmclLogger.getInstance().warn(
        'GameRepository',
        `读取版本 JSON 失败，跳过: ${versionId}`
      );
      return undefined;
    }
    let raw: MinecraftVersionJson;
    try {
      raw = JSON.parse(readResult.data) as MinecraftVersionJson;
    } catch (error) {
      HmclLogger.getInstance().warn(
        'GameRepository',
        `版本 JSON 解析失败，跳过: ${versionId}`
      );
      return undefined;
    }
    if (raw === undefined || raw === null) {
      return undefined;
    }
    const settings: VersionSettings = await this.getVersionSettings(versionId);
    const gameDir: string = settings.isolationMode === VersionIsolationMode.SHARED
      ? this.baseDir
      : versionDir;
    const libraries: LibraryEntry[] =
      (raw.libraries !== undefined && Array.isArray(raw.libraries))
        ? raw.libraries
        : [];
    const modLoader: ModLoaderType = GameRepository.detectModLoader(versionId, libraries);
    const loaderVersion: string = GameRepository.detectLoaderVersion(versionId, libraries, modLoader);
    const minecraftVersion: string = await this.resolveMinecraftVersion(versionId, raw);
    const modCount: number = await this.countMods(gameDir);

    const instance: GameInstance = {
      id: versionId,
      minecraftVersion: minecraftVersion,
      modLoader: modLoader,
      versionDir: versionDir,
      gameDir: gameDir,
      jarPath: this.getVersionJarPath(versionId),
      jsonPath: jsonPath,
      modCount: modCount,
      settings: settings
    };
    if (raw.inheritsFrom !== undefined && raw.inheritsFrom.trim().length > 0) {
      instance.inheritsFrom = raw.inheritsFrom.trim();
    }
    if (modLoader !== ModLoaderType.VANILLA && loaderVersion.length > 0) {
      instance.modLoaderVersion = loaderVersion;
    }
    return instance;
  }

  private async resolveMinecraftVersion(versionId: string, raw: MinecraftVersionJson): Promise<string> {
    let currentId: string = versionId;
    let inheritsFrom: string | undefined = raw.inheritsFrom;
    const visited: string[] = [versionId];
    while (inheritsFrom !== undefined && inheritsFrom.trim().length > 0) {
      const parentId: string = inheritsFrom.trim();
      if (visited.indexOf(parentId) >= 0 || !GameRepository.isSafeId(parentId)) {
        break;
      }
      visited.push(parentId);
      currentId = parentId;
      const parentJsonPath: string = this.getVersionJsonPath(parentId);
      if (!FileSystemHelper.isFileSync(parentJsonPath)) {
        break;
      }
      const readResult: CoreResult<string> = await FileSystemHelper.readText(parentJsonPath);
      if (!readResult.ok || readResult.data === undefined) {
        break;
      }
      try {
        const parsed: MinecraftVersionJson = JSON.parse(readResult.data) as MinecraftVersionJson;
        inheritsFrom = parsed.inheritsFrom;
      } catch (error) {
        break;
      }
    }
    return currentId;
  }

  private async countMods(gameDir: string): Promise<number> {
    const modsDir: string = PathUtils.join(gameDir, 'mods');
    if (!FileSystemHelper.isDirectorySync(modsDir)) {
      return 0;
    }
    const listResult: CoreResult<string[]> = await FileSystemHelper.listDir(modsDir);
    if (!listResult.ok || listResult.data === undefined) {
      return 0;
    }
    let count: number = 0;
    for (const name of listResult.data) {
      const lower: string = name.toLowerCase();
      if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled')) {
        continue;
      }
      if (FileSystemHelper.isFileSync(PathUtils.join(modsDir, name))) {
        count += 1;
      }
    }
    return count;
  }

  private static detectModLoader(id: string, libraries: LibraryEntry[]): ModLoaderType {
    const lowerId: string = id.toLowerCase();
    const names: string[] = [];
    for (const library of libraries) {
      if (library !== undefined && library !== null &&
        typeof library.name === 'string') {
        names.push(library.name.toLowerCase());
      }
    }
    if (lowerId.indexOf('quilt') >= 0) {
      return ModLoaderType.QUILT;
    }
    for (const name of names) {
      if (name.startsWith('org.quiltmc:quilt-loader') || name.indexOf('quilt-loader') >= 0) {
        return ModLoaderType.QUILT;
      }
    }
    if (lowerId.indexOf('neoforge') >= 0) {
      return ModLoaderType.NEOFORGE;
    }
    for (const name of names) {
      if (name.indexOf('neoforge') >= 0 || name.startsWith('net.neoforged:')) {
        return ModLoaderType.NEOFORGE;
      }
    }
    if (lowerId.indexOf('fabric') >= 0) {
      return ModLoaderType.FABRIC;
    }
    for (const name of names) {
      if (name.startsWith('net.fabricmc:fabric-loader') ||
        name.indexOf('fabric-loader') >= 0) {
        return ModLoaderType.FABRIC;
      }
    }
    if (lowerId.indexOf('forge') >= 0) {
      return ModLoaderType.FORGE;
    }
    for (const name of names) {
      if (name.startsWith('net.minecraftforge:') ||
        name.indexOf('minecraftforge') >= 0) {
        return ModLoaderType.FORGE;
      }
    }
    return ModLoaderType.VANILLA;
  }

  private static detectLoaderVersion(
    id: string,
    libraries: LibraryEntry[],
    loader: ModLoaderType
  ): string {
    if (loader === ModLoaderType.VANILLA) {
      return '';
    }
    for (const library of libraries) {
      if (library === undefined || library === null ||
        typeof library.name !== 'string') {
        continue;
      }
      const parts: string[] = library.name.split(':');
      if (parts.length < 3) {
        continue;
      }
      const groupArtifact: string = (parts[0] + ':' + parts[1]).toLowerCase();
      if (loader === ModLoaderType.FABRIC && groupArtifact === 'net.fabricmc:fabric-loader') {
        return parts[2];
      }
      if (loader === ModLoaderType.QUILT && groupArtifact === 'org.quiltmc:quilt-loader') {
        return parts[2];
      }
      if (loader === ModLoaderType.NEOFORGE &&
        (groupArtifact === 'net.neoforged:neoforge' ||
          groupArtifact === 'net.neoforged:forge')) {
        return parts[2];
      }
      if (loader === ModLoaderType.FORGE &&
        (groupArtifact === 'net.minecraftforge:forge' ||
          groupArtifact === 'net.minecraftforge:fmlloader')) {
        return parts[2];
      }
    }
    const lowerId: string = id.toLowerCase();
    let keyword: string = '';
    if (loader === ModLoaderType.FABRIC) {
      keyword = 'fabric';
    } else if (loader === ModLoaderType.QUILT) {
      keyword = 'quilt';
    } else if (loader === ModLoaderType.NEOFORGE) {
      keyword = 'neoforge';
    } else if (loader === ModLoaderType.FORGE) {
      keyword = 'forge';
    }
    if (keyword.length > 0) {
      const marker: string = '-' + keyword + '-';
      const markerIndex: number = lowerId.indexOf(marker);
      if (markerIndex >= 0) {
        const rest: string = id.substring(markerIndex + marker.length);
        if (rest.length > 0) {
          return rest;
        }
      }
    }
    return '';
  }

  // ---------------------------------------------------------------------------
  // Version JSON merge helpers
  // ---------------------------------------------------------------------------

  private static normalizeVersionJson(raw: MinecraftVersionJson, fallbackId: string): MinecraftVersionJson {
    const libraries: LibraryEntry[] =
      (raw.libraries !== undefined && Array.isArray(raw.libraries))
        ? raw.libraries
        : [];
    const normalized: MinecraftVersionJson = {
      id: raw.id !== undefined && raw.id.length > 0 ? raw.id : fallbackId,
      mainClass: raw.mainClass !== undefined ? raw.mainClass : '',
      libraries: libraries
    };
    if (raw.type !== undefined) {
      normalized.type = raw.type;
    }
    if (raw.minecraftArguments !== undefined) {
      normalized.minecraftArguments = raw.minecraftArguments;
    }
    if (raw.arguments !== undefined && raw.arguments !== null) {
      const copied: VersionArgumentsInfo = {};
      if (raw.arguments.game !== undefined && Array.isArray(raw.arguments.game)) {
        copied.game = raw.arguments.game.slice();
      }
      if (raw.arguments.jvm !== undefined && Array.isArray(raw.arguments.jvm)) {
        copied.jvm = raw.arguments.jvm.slice();
      }
      normalized.arguments = copied;
    }
    if (raw.assetIndex !== undefined) {
      normalized.assetIndex = raw.assetIndex;
    }
    if (raw.assets !== undefined) {
      normalized.assets = raw.assets;
    }
    if (raw.downloads !== undefined) {
      normalized.downloads = raw.downloads;
    }
    if (raw.javaVersion !== undefined) {
      normalized.javaVersion = raw.javaVersion;
    }
    return normalized;
  }

  private static mergeChildWithParent(
    child: MinecraftVersionJson,
    parent: MinecraftVersionJson
  ): MinecraftVersionJson {
    const libraries: LibraryEntry[] = [];
    const seenKeys: string[] = [];
    for (const library of child.libraries) {
      if (library === undefined || library === null ||
        typeof library.name !== 'string') {
        continue;
      }
      const key: string = GameRepository.libraryKey(library);
      if (seenKeys.indexOf(key) >= 0) {
        continue;
      }
      seenKeys.push(key);
      libraries.push(library);
    }
    for (const library of parent.libraries) {
      if (library === undefined || library === null ||
        typeof library.name !== 'string') {
        continue;
      }
      const key: string = GameRepository.libraryKey(library);
      if (seenKeys.indexOf(key) >= 0) {
        continue;
      }
      seenKeys.push(key);
      libraries.push(library);
    }

    const merged: MinecraftVersionJson = {
      id: child.id.length > 0 ? child.id : parent.id,
      mainClass: child.mainClass.length > 0 ? child.mainClass : parent.mainClass,
      libraries: libraries
    };

    if (child.arguments !== undefined || parent.arguments !== undefined) {
      const game: Array<string | Record<string, Object>> = [];
      const jvm: Array<string | Record<string, Object>> = [];
      if (parent.arguments !== undefined) {
        if (parent.arguments.game !== undefined) {
          for (const arg of parent.arguments.game) {
            game.push(arg);
          }
        }
        if (parent.arguments.jvm !== undefined) {
          for (const arg of parent.arguments.jvm) {
            jvm.push(arg);
          }
        }
      }
      if (child.arguments !== undefined) {
        if (child.arguments.game !== undefined) {
          for (const arg of child.arguments.game) {
            game.push(arg);
          }
        }
        if (child.arguments.jvm !== undefined) {
          for (const arg of child.arguments.jvm) {
            jvm.push(arg);
          }
        }
      }
      const combined: VersionArgumentsInfo = { game: game, jvm: jvm };
      merged.arguments = combined;
    }
    if (child.type !== undefined && child.type.length > 0) {
      merged.type = child.type;
    } else if (parent.type !== undefined) {
      merged.type = parent.type;
    }
    if (child.minecraftArguments !== undefined && child.minecraftArguments.length > 0) {
      merged.minecraftArguments = child.minecraftArguments;
    } else if (parent.minecraftArguments !== undefined) {
      merged.minecraftArguments = parent.minecraftArguments;
    }
    if (child.assetIndex !== undefined) {
      merged.assetIndex = child.assetIndex;
    } else if (parent.assetIndex !== undefined) {
      merged.assetIndex = parent.assetIndex;
    }
    if (child.assets !== undefined && child.assets.length > 0) {
      merged.assets = child.assets;
    } else if (parent.assets !== undefined) {
      merged.assets = parent.assets;
    }
    if (child.downloads !== undefined) {
      merged.downloads = child.downloads;
    } else if (parent.downloads !== undefined) {
      merged.downloads = parent.downloads;
    }
    if (child.javaVersion !== undefined) {
      merged.javaVersion = child.javaVersion;
    } else if (parent.javaVersion !== undefined) {
      merged.javaVersion = parent.javaVersion;
    }
    return merged;
  }

  private static libraryKey(library: LibraryEntry): string {
    const parts: string[] = library.name.split(':');
    if (parts.length >= 3) {
      const classifier: string = parts.length >= 4 ? parts[3] : '';
      return parts[0] + ':' + parts[1] +
        (classifier.length > 0 ? ':' + classifier : '');
    }
    return library.name;
  }

  // ---------------------------------------------------------------------------
  // Settings helpers
  // ---------------------------------------------------------------------------

  private createDefaultSettings(versionId: string): VersionSettings {
    const settings: VersionSettings = {
      versionId: versionId,
      isolationMode: VersionIsolationMode.ISOLATED,
      maxMemoryMb: DEFAULT_MAX_MEMORY_MB,
      minMemoryMb: DEFAULT_MIN_MEMORY_MB,
      javaRuntimeId: DEFAULT_JAVA_RUNTIME_ID,
      renderer: DEFAULT_RENDERER,
      extraJvmArgs: [],
      extraGameArgs: [],
      fullscreen: false
    };
    return settings;
  }

  private normalizeSettings(settings: VersionSettings, versionId: string): VersionSettings {
    const raw: RawVersionSettings = {
      versionId: settings.versionId,
      isolationMode: settings.isolationMode,
      maxMemoryMb: settings.maxMemoryMb,
      minMemoryMb: settings.minMemoryMb,
      javaRuntimeId: settings.javaRuntimeId,
      renderer: settings.renderer,
      extraJvmArgs: settings.extraJvmArgs,
      extraGameArgs: settings.extraGameArgs,
      resolutionScale: settings.resolutionScale,
      fullscreen: settings.fullscreen
    };
    if (settings.notes !== undefined) {
      raw.notes = settings.notes;
    }
    return this.normalizeRawSettings(raw, versionId);
  }

  private normalizeRawSettings(raw: RawVersionSettings, versionId: string): VersionSettings {
    const defaults: VersionSettings = this.createDefaultSettings(versionId);
    let maxMemory: number = defaults.maxMemoryMb;
    if (raw.maxMemoryMb !== undefined && raw.maxMemoryMb > 0) {
      maxMemory = Math.floor(raw.maxMemoryMb);
    }
    let minMemory: number = defaults.minMemoryMb;
    if (raw.minMemoryMb !== undefined && raw.minMemoryMb > 0) {
      minMemory = Math.floor(raw.minMemoryMb);
    }
    if (minMemory > maxMemory) {
      minMemory = maxMemory;
    }
    let isolationMode: VersionIsolationMode = VersionIsolationMode.ISOLATED;
    if (raw.isolationMode === VersionIsolationMode.SHARED) {
      isolationMode = VersionIsolationMode.SHARED;
    }
    let renderer: RendererBackend = defaults.renderer;
    if (raw.renderer === RendererBackend.MOBILE_GLUES) {
      renderer = RendererBackend.MOBILE_GLUES;
    } else if (raw.renderer === RendererBackend.GL4ES) {
      renderer = RendererBackend.GL4ES;
    } else if (raw.renderer === RendererBackend.ZINK_VULKAN) {
      renderer = RendererBackend.ZINK_VULKAN;
    }
    const javaRuntimeId: string =
      raw.javaRuntimeId !== undefined && raw.javaRuntimeId.trim().length > 0
        ? raw.javaRuntimeId.trim()
        : DEFAULT_JAVA_RUNTIME_ID;
    const extraJvmArgs: string[] = [];
    if (raw.extraJvmArgs !== undefined && Array.isArray(raw.extraJvmArgs)) {
      for (const arg of raw.extraJvmArgs) {
        if (typeof arg === 'string') {
          extraJvmArgs.push(arg);
        }
      }
    }
    const extraGameArgs: string[] = [];
    if (raw.extraGameArgs !== undefined && Array.isArray(raw.extraGameArgs)) {
      for (const arg of raw.extraGameArgs) {
        if (typeof arg === 'string') {
          extraGameArgs.push(arg);
        }
      }
    }
    let resolutionScale: number | undefined = undefined;
    if (raw.resolutionScale !== undefined &&
      raw.resolutionScale >= 0.35 && raw.resolutionScale <= 1.0) {
      resolutionScale = raw.resolutionScale;
    }
    const normalized: VersionSettings = {
      versionId: versionId,
      isolationMode: isolationMode,
      maxMemoryMb: maxMemory,
      minMemoryMb: minMemory,
      javaRuntimeId: javaRuntimeId,
      renderer: renderer,
      extraJvmArgs: extraJvmArgs,
      extraGameArgs: extraGameArgs,
      fullscreen: raw.fullscreen === true
    };
    if (resolutionScale !== undefined) {
      normalized.resolutionScale = resolutionScale;
    }
    if (raw.notes !== undefined && typeof raw.notes === 'string') {
      normalized.notes = raw.notes;
    }
    return normalized;
  }

  // ---------------------------------------------------------------------------
  // Utilities
  // ---------------------------------------------------------------------------

  public static isSafeId(versionId: string): boolean {
    if (versionId.length === 0 || versionId === '.' || versionId === '..') {
      return false;
    }
    if (versionId.indexOf('/') >= 0 || versionId.indexOf('\\') >= 0 ||
      versionId.indexOf('\0') >= 0) {
      return false;
    }
    return versionId.trim() === versionId;
  }

  private static copyFailure<T>(
    source: FailureCarrier,
    fallbackCode: string,
    fallbackMessage: string
  ): CoreResult<T> {
    if (source.error !== undefined) {
      return ResultFactory.failure<T>(source.error.code, source.error.message, source.error.detail);
    }
    return ResultFactory.failure<T>(fallbackCode, fallbackMessage);
  }

  private static errorText<T>(result: CoreResult<T>): string {
    if (result.error === undefined) {
      return '未知错误';
    }
    if (result.error.detail !== undefined && result.error.detail.length > 0) {
      return `${result.error.message} (${result.error.detail})`;
    }
    return result.error.message;
  }

  private static describeError(error: Object): string {
    if (error === undefined || error === null) {
      return '未知错误';
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
