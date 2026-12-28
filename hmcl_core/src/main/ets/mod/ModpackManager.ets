import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError, zlib } from '@kit.BasicServicesKit';
import {
  CancellationToken,
  CoreError,
  CoreResult,
  ProgressListener,
  ResultFactory
} from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import {
  DownloadBatchReport,
  DownloadOptions,
  DownloadTaskItem,
  IDownloadProvider,
  IDownloadScheduler,
  VersionManifest,
  VersionSummary
} from '../download/DownloadModels';
import { DownloadScheduler } from '../download/DownloadScheduler';
import { GameInstallReport, GameInstallTask } from '../download/GameInstallTask';
import { VersionListService } from '../download/VersionListService';
import { GameInstance, MinecraftVersionJson } from '../game/GameModels';
import { FabricInstaller } from './FabricInstaller';
import { ForgeInstaller } from './ForgeInstaller';
import { ModLoaderType } from './ModModels';
import { NeoForgeInstaller } from './NeoForgeInstaller';
import { ZipMetadataReader } from './ZipMetadataReader';

const LOG_TAG: string = 'ModpackManager';

const MODPACK_TMP_ROOT: string = '.modpack_tmp';
const DEFAULT_OVERRIDES_DIR: string = 'overrides';
const CLIENT_OVERRIDES_DIR: string = 'client-overrides';
const MRPACK_INDEX_NAME: string = 'modrinth.index.json';
const MCBBS_META_NAME: string = 'mcbbs.packmeta';
const CURSEFORGE_MANIFEST_NAME: string = 'manifest.json';

const MAX_INSTANCE_ID_LENGTH: number = 64;
const MAX_CUSTOM_NAME_PART_LENGTH: number = 48;
const MAX_PACK_NAME_PART_LENGTH: number = 32;

const MODPACK_DOWNLOAD_OPTIONS: DownloadOptions = {
  maxConcurrency: 4,
  maxRetries: 2,
  timeoutMs: 30000,
  verifySha1: true
};

// zlib.Options 枚举用法与 JavaRuntimeInstaller 保持一致；解压时目录必须已存在。
const MODPACK_DECOMPRESS_OPTIONS: zlib.Options = {
  level: zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION,
  memLevel: zlib.MemLevel.MEM_LEVEL_DEFAULT,
  strategy: zlib.CompressStrategy.COMPRESS_STRATEGY_DEFAULT_STRATEGY
};

// keepTopLevelFolder=false 让临时目录内容直接位于压缩包根（mcbbs.packmeta 等）。
const MODPACK_COMPRESS_OPTIONS: zlib.Options = {
  level: zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION,
  memLevel: zlib.MemLevel.MEM_LEVEL_DEFAULT,
  strategy: zlib.CompressStrategy.COMPRESS_STRATEGY_DEFAULT_STRATEGY,
  keepTopLevelFolder: false
};

// 导出只复制白名单条目；该黑名单作为额外防线，避免以后扩展白名单时夹带。
const EXPORT_EXCLUDED_TOP_LEVEL: string[] = [
  'logs',
  'crash-reports',
  'mobileglues',
  'last_jvm_output.log'
];

export interface ModpackInspectInfo {
  format: string;            // 'mrpack' | 'curseforge' | 'mcbbs'
  name: string;
  version: string;
  author: string;
  description: string;
  minecraftVersion: string;
  loaderType: ModLoaderType; // 仅 VANILLA/FABRIC/FORGE/NEOFORGE（其他按 VANILLA 或报错）
  loaderVersion: string;
  fileCount: number;
  hasOverrides: boolean;
}

export interface ModpackExportOptions {
  format: string;            // 'hmcl' | 'mrpack'
  name: string;
  version: string;
  author: string;
  description: string;
  includeConfig: boolean;
  includeResourcePacks: boolean;
  includeShaderPacks: boolean;
  includeSaves: boolean;
}

export interface ModpackImportReport {
  instanceId: string;
  instanceName: string;
  format: string;
  minecraftVersion: string;
  loaderType: ModLoaderType;
  loaderVersion: string;
  downloadedFiles: number;
  skippedRemoteFiles: number;
  failedFiles: number;
  overridesCopied: number;
  warnings: string[];
}

// ---------------------------------------------------------------------------
// JSON manifest interfaces (all fields are optional: parsed JSON is untrusted).
// ---------------------------------------------------------------------------

interface ModrinthFileHashes {
  sha1?: string;
  sha512?: string;
}

interface ModrinthEnvironment {
  client?: string;
  server?: string;
}

interface ModrinthFileEntry {
  path?: string;
  hashes?: ModrinthFileHashes;
  downloads?: string[];
  fileSize?: number;
  env?: ModrinthEnvironment;
}

interface ModrinthIndex {
  formatVersion?: number;
  game?: string;
  versionId?: string;
  name?: string;
  summary?: string;
  files?: ModrinthFileEntry[];
  dependencies?: Record<string, string>;
}

interface RawModLoader {
  id?: string;
  primary?: boolean;
}

interface RawMinecraftSpec {
  version?: string;
  modLoaders?: RawModLoader[];
}

interface CurseForgeFileEntry {
  projectID?: number;
  fileID?: number;
  required?: boolean;
  downloadUrl?: string;
  path?: string;
  sha1?: string;
  fileSize?: number;
  fileName?: string;
}

interface CurseForgeManifest {
  manifestType?: string;
  manifestVersion?: number;
  name?: string;
  version?: string;
  author?: string;
  description?: string;
  minecraft?: RawMinecraftSpec;
  files?: CurseForgeFileEntry[];
  overrides?: string;
}

interface McbbsAddonEntry {
  id?: string;
  version?: string;
}

interface McbbsFileEntry {
  path?: string;
  urls?: string[];
  url?: string;
  sha1?: string;
  hash?: string;
  fileSize?: number;
  size?: number;
  type?: string;
  force?: boolean;
}

interface McbbsPackMeta {
  manifestType?: string;
  manifestVersion?: number;
  name?: string;
  version?: string;
  author?: string;
  description?: string;
  addons?: McbbsAddonEntry[];
  minecraft?: RawMinecraftSpec;
  files?: McbbsFileEntry[];
  overrides?: string;
}

// ---------------------------------------------------------------------------
// Internal helper contracts.
// ---------------------------------------------------------------------------

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

interface ManifestLocation {
  format: string;
  entryName: string;
  normalizedName: string;
  rootPrefix: string;
}

interface ModpackArchiveInspection {
  info: ModpackInspectInfo;
  entryNames: string[];
  manifestEntryName: string;
  manifestRelativePath: string;
  rootPrefix: string;
  overridesDir: string;
  mrpackFiles: ModrinthFileEntry[];
  mcbbsFiles: McbbsFileEntry[];
  curseForgeFiles: CurseForgeFileEntry[];
}

interface LoaderResolution {
  loaderType: ModLoaderType;
  loaderVersion: string;
  unsupportedName: string;
}

interface RemoteDownloadPlan {
  tasks: DownloadTaskItem[];
  skippedCount: number;
  invalidCount: number;
}

interface ExportLoaderEntry {
  id: string;
  primary: boolean;
}

interface ExportMinecraftSpec {
  version: string;
  modLoaders: ExportLoaderEntry[];
}

/**
 * Integrates inspect/import/export for Modrinth (.mrpack), CurseForge and
 * MCBBS/HMCL style modpacks. Imported instances always live in an isolated
 * directory below <minecraftDir>/versions/<instanceId>.
 *
 * All public asynchronous APIs return CoreResult and never throw.
 */
export class ModpackManager {
  private readonly minecraftDir: string;
  private readonly provider: IDownloadProvider;
  private readonly scheduler: IDownloadScheduler;

  public constructor(
    minecraftDir: string,
    provider: IDownloadProvider,
    scheduler?: IDownloadScheduler
  ) {
    const trimmedDir: string = minecraftDir.trim();
    this.minecraftDir = trimmedDir.length > 0 ? PathUtils.normalize(trimmedDir) : '.';
    this.provider = provider;
    this.scheduler = scheduler !== undefined ? scheduler : new DownloadScheduler();
  }

  // -------------------------------------------------------------------------
  // Public API
  // -------------------------------------------------------------------------

  public async inspectModpack(archivePath: string): Promise<CoreResult<ModpackInspectInfo>> {
    try {
      const inspectionResult: CoreResult<ModpackArchiveInspection> =
        await this.inspectArchive(archivePath);
      if (!inspectionResult.ok || inspectionResult.data === undefined) {
        return ModpackManager.copyFailure<ModpackInspectInfo>(
          inspectionResult,
          'MODPACK_INSPECT_FAILED',
          `解析整合包失败: ${archivePath}`
        );
      }
      return ResultFactory.success<ModpackInspectInfo>(inspectionResult.data.info);
    } catch (error) {
      const detail: string = ModpackManager.describeError(error as Object);
      HmclLogger.getInstance().error(LOG_TAG, `解析整合包异常: ${detail}`);
      return ResultFactory.failure<ModpackInspectInfo>(
        'MODPACK_INSPECT_FAILED',
        `解析整合包异常: ${archivePath}`,
        detail
      );
    }
  }

  public async importModpack(
    archivePath: string,
    customInstanceName: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<ModpackImportReport>> {
    try {
      return await this.doImportModpack(archivePath, customInstanceName, token, onProgress);
    } catch (error) {
      const detail: string = ModpackManager.describeError(error as Object);
      HmclLogger.getInstance().error(LOG_TAG, `导入整合包异常: ${detail}`);
      return ResultFactory.failure<ModpackImportReport>(
        'MODPACK_IMPORT_FAILED',
        `导入整合包异常: ${archivePath}`,
        detail
      );
    }
  }

  public async exportModpack(
    instance: GameInstance,
    options: ModpackExportOptions,
    outputPath: string
  ): Promise<CoreResult<string>> {
    try {
      return await this.doExportModpack(instance, options, outputPath);
    } catch (error) {
      const detail: string = ModpackManager.describeError(error as Object);
      HmclLogger.getInstance().error(LOG_TAG, `导出整合包异常: ${detail}`);
      return ResultFactory.failure<string>(
        'MODPACK_EXPORT_FAILED',
        `导出整合包异常: ${outputPath}`,
        detail
      );
    }
  }

  // -------------------------------------------------------------------------
  // Inspection
  // -------------------------------------------------------------------------

  private async inspectArchive(
    archivePath: string
  ): Promise<CoreResult<ModpackArchiveInspection>> {
    if (archivePath.trim().length === 0) {
      return ResultFactory.failure<ModpackArchiveInspection>(
        'MODPACK_INVALID_PATH',
        '整合包文件路径为空'
      );
    }
    const entriesResult: CoreResult<string[]> = await ZipMetadataReader.listEntries(archivePath);
    if (!entriesResult.ok || entriesResult.data === undefined) {
      return ModpackManager.copyFailure<ModpackArchiveInspection>(
        entriesResult,
        'MODPACK_ARCHIVE_READ_FAILED',
        `读取整合包失败: ${archivePath}`
      );
    }
    const entries: string[] = entriesResult.data;
    const location: ManifestLocation | undefined = ModpackManager.locateManifest(entries);
    if (location === undefined) {
      return ResultFactory.failure<ModpackArchiveInspection>(
        'MODPACK_MANIFEST_NOT_FOUND',
        'ZIP 中未找到整合包清单（仅支持根目录或顶层单层目录的 modrinth.index.json / mcbbs.packmeta / manifest.json）'
      );
    }
    const textResult: CoreResult<string | undefined> =
      await ZipMetadataReader.readEntryText(archivePath, location.entryName);
    if (!textResult.ok) {
      return ModpackManager.copyFailure<ModpackArchiveInspection>(
        textResult,
        'MODPACK_MANIFEST_READ_FAILED',
        `读取整合包清单失败: ${location.entryName}`
      );
    }
    if (textResult.data === undefined) {
      return ResultFactory.failure<ModpackArchiveInspection>(
        'MODPACK_MANIFEST_READ_FAILED',
        `无法读取整合包清单: ${location.entryName}`
      );
    }
    const manifestText: string = textResult.data;
    const fallbackName: string = ModpackManager.derivePackName(archivePath);

    if (location.format === 'mrpack') {
      let raw: ModrinthIndex;
      try {
        raw = JSON.parse(manifestText) as ModrinthIndex;
      } catch (error) {
        return ResultFactory.failure<ModpackArchiveInspection>(
          'MODPACK_MANIFEST_PARSE_FAILED',
          `modrinth.index.json 不是有效 JSON: ${location.entryName}`,
          ModpackManager.describeError(error as Object)
        );
      }
      if (raw === undefined || raw === null || Array.isArray(raw)) {
        return ResultFactory.failure<ModpackArchiveInspection>(
          'MODPACK_MANIFEST_PARSE_FAILED',
          `modrinth.index.json 内容为空或不是 JSON 对象: ${location.entryName}`
        );
      }
      return ModpackManager.buildModrinthInspection(raw, entries, location, fallbackName);
    }

    if (location.format === 'mcbbs') {
      let raw: McbbsPackMeta;
      try {
        raw = JSON.parse(manifestText) as McbbsPackMeta;
      } catch (error) {
        return ResultFactory.failure<ModpackArchiveInspection>(
          'MODPACK_MANIFEST_PARSE_FAILED',
          `mcbbs.packmeta 不是有效 JSON: ${location.entryName}`,
          ModpackManager.describeError(error as Object)
        );
      }
      if (raw === undefined || raw === null || Array.isArray(raw)) {
        return ResultFactory.failure<ModpackArchiveInspection>(
          'MODPACK_MANIFEST_PARSE_FAILED',
          `mcbbs.packmeta 内容为空或不是 JSON 对象: ${location.entryName}`
        );
      }
      return ModpackManager.buildMcbbsInspection(raw, entries, location, fallbackName);
    }

    let raw: CurseForgeManifest;
    try {
      raw = JSON.parse(manifestText) as CurseForgeManifest;
    } catch (error) {
      return ResultFactory.failure<ModpackArchiveInspection>(
        'MODPACK_MANIFEST_PARSE_FAILED',
        `manifest.json 不是有效 JSON: ${location.entryName}`,
        ModpackManager.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null || Array.isArray(raw)) {
      return ResultFactory.failure<ModpackArchiveInspection>(
        'MODPACK_MANIFEST_PARSE_FAILED',
        `manifest.json 内容为空或不是 JSON 对象: ${location.entryName}`
      );
    }
    return ModpackManager.buildCurseForgeInspection(raw, entries, location, fallbackName);
  }

  private static buildModrinthInspection(
    raw: ModrinthIndex,
    entries: string[],
    location: ManifestLocation,
    fallbackName: string
  ): CoreResult<ModpackArchiveInspection> {
    let files: ModrinthFileEntry[] = [];
    if (raw.files !== undefined && raw.files !== null && Array.isArray(raw.files)) {
      files = raw.files.slice();
    }
    let dependencies: Record<string, string> | undefined = undefined;
    if (raw.dependencies !== undefined && raw.dependencies !== null) {
      dependencies = raw.dependencies;
    }
    const loader: LoaderResolution = ModpackManager.resolveModrinthLoader(dependencies);
    if (loader.unsupportedName.length > 0) {
      return ModpackManager.unsupportedLoaderFailure(loader.unsupportedName);
    }
    const hasOverrides: boolean =
      ModpackManager.hasOverridesDirectory(entries, location.rootPrefix, DEFAULT_OVERRIDES_DIR) ||
      ModpackManager.hasOverridesDirectory(entries, location.rootPrefix, CLIENT_OVERRIDES_DIR);
    const info: ModpackInspectInfo = {
      format: 'mrpack',
      name: ModpackManager.textOrFallback(raw.name, fallbackName),
      version: ModpackManager.safeText(raw.versionId),
      author: '',
      description: ModpackManager.safeText(raw.summary),
      minecraftVersion: ModpackManager.readDependency(dependencies, 'minecraft'),
      loaderType: loader.loaderType,
      loaderVersion: loader.loaderVersion,
      fileCount: files.length,
      hasOverrides: hasOverrides
    };
    const inspection: ModpackArchiveInspection = {
      info: info,
      entryNames: entries.slice(),
      manifestEntryName: location.entryName,
      manifestRelativePath: location.normalizedName,
      rootPrefix: location.rootPrefix,
      overridesDir: DEFAULT_OVERRIDES_DIR,
      mrpackFiles: files,
      mcbbsFiles: [],
      curseForgeFiles: []
    };
    return ResultFactory.success<ModpackArchiveInspection>(inspection);
  }

  private static buildCurseForgeInspection(
    raw: CurseForgeManifest,
    entries: string[],
    location: ManifestLocation,
    fallbackName: string
  ): CoreResult<ModpackArchiveInspection> {
    if (raw.manifestType !== 'minecraftModpack') {
      return ResultFactory.failure<ModpackArchiveInspection>(
        'MODPACK_CURSEFORGE_MANIFEST_INVALID',
        'manifest.json 不是 CurseForge 整合包清单（manifestType 必须为 minecraftModpack）'
      );
    }
    let files: CurseForgeFileEntry[] = [];
    if (raw.files !== undefined && raw.files !== null && Array.isArray(raw.files)) {
      files = raw.files.slice();
    }
    let minecraftVersion: string = '';
    let loaderId: string = '';
    if (raw.minecraft !== undefined && raw.minecraft !== null) {
      if (typeof raw.minecraft.version === 'string') {
        minecraftVersion = raw.minecraft.version.trim();
      }
      loaderId = ModpackManager.pickPrimaryLoaderId(raw.minecraft.modLoaders);
    }
    const loader: LoaderResolution = ModpackManager.resolveLoaderId(loaderId);
    if (loader.unsupportedName.length > 0) {
      return ModpackManager.unsupportedLoaderFailure(loader.unsupportedName);
    }
    const overridesDir: string = ModpackManager.resolveOverridesDirectory(raw.overrides);
    const hasOverrides: boolean =
      ModpackManager.hasOverridesDirectory(entries, location.rootPrefix, overridesDir) ||
      ModpackManager.hasOverridesDirectory(entries, location.rootPrefix, CLIENT_OVERRIDES_DIR);
    const info: ModpackInspectInfo = {
      format: 'curseforge',
      name: ModpackManager.textOrFallback(raw.name, fallbackName),
      version: ModpackManager.safeText(raw.version),
      author: ModpackManager.safeText(raw.author),
      description: ModpackManager.safeText(raw.description),
      minecraftVersion: minecraftVersion,
      loaderType: loader.loaderType,
      loaderVersion: loader.loaderVersion,
      fileCount: files.length,
      hasOverrides: hasOverrides
    };
    const inspection: ModpackArchiveInspection = {
      info: info,
      entryNames: entries.slice(),
      manifestEntryName: location.entryName,
      manifestRelativePath: location.normalizedName,
      rootPrefix: location.rootPrefix,
      overridesDir: overridesDir,
      mrpackFiles: [],
      mcbbsFiles: [],
      curseForgeFiles: files
    };
    return ResultFactory.success<ModpackArchiveInspection>(inspection);
  }

  private static buildMcbbsInspection(
    raw: McbbsPackMeta,
    entries: string[],
    location: ManifestLocation,
    fallbackName: string
  ): CoreResult<ModpackArchiveInspection> {
    let files: McbbsFileEntry[] = [];
    if (raw.files !== undefined && raw.files !== null && Array.isArray(raw.files)) {
      files = raw.files.slice();
    }
    let minecraftVersion: string = '';
    let loader: LoaderResolution | undefined = undefined;
    if (raw.addons !== undefined && raw.addons !== null && Array.isArray(raw.addons)) {
      for (const addon of raw.addons) {
        if (addon === undefined || addon === null) {
          continue;
        }
        const addonId: string = typeof addon.id === 'string' ? addon.id.trim().toLowerCase() : '';
        const addonVersion: string = typeof addon.version === 'string' ? addon.version.trim() : '';
        if (addonId === 'game' && addonVersion.length > 0) {
          minecraftVersion = addonVersion;
        } else if (loader === undefined && (addonId === 'fabric' || addonId === 'fabric-loader')) {
          loader = {
            loaderType: ModLoaderType.FABRIC,
            loaderVersion: addonVersion,
            unsupportedName: ''
          };
        } else if (loader === undefined && addonId === 'neoforge') {
          loader = {
            loaderType: ModLoaderType.NEOFORGE,
            loaderVersion: addonVersion,
            unsupportedName: ''
          };
        } else if (loader === undefined && addonId === 'forge') {
          loader = {
            loaderType: ModLoaderType.FORGE,
            loaderVersion: addonVersion,
            unsupportedName: ''
          };
        } else if (loader === undefined && addonId === 'quilt') {
          loader = {
            loaderType: ModLoaderType.UNKNOWN,
            loaderVersion: '',
            unsupportedName: 'quilt'
          };
        }
      }
    }
    if (raw.minecraft !== undefined && raw.minecraft !== null) {
      if (minecraftVersion.length === 0 && typeof raw.minecraft.version === 'string') {
        minecraftVersion = raw.minecraft.version.trim();
      }
      if (loader === undefined) {
        const loaderId: string = ModpackManager.pickPrimaryLoaderId(raw.minecraft.modLoaders);
        loader = ModpackManager.resolveLoaderId(loaderId);
      }
    }
    if (loader === undefined) {
      loader = { loaderType: ModLoaderType.VANILLA, loaderVersion: '', unsupportedName: '' };
    }
    if (loader.unsupportedName.length > 0) {
      return ModpackManager.unsupportedLoaderFailure(loader.unsupportedName);
    }
    let remoteFileCount: number = 0;
    for (const file of files) {
      if (file === undefined || file === null) {
        continue;
      }
      const entryType: string = typeof file.type === 'string' ? file.type.trim().toLowerCase() : '';
      const hasUrl: boolean = ModpackManager.normalizeHttpUrls(file.urls, file.url).length > 0;
      if (entryType === 'addon' && !hasUrl) {
        continue;
      }
      remoteFileCount += 1;
    }
    const overridesDir: string = ModpackManager.resolveOverridesDirectory(raw.overrides);
    const hasOverrides: boolean =
      ModpackManager.hasOverridesDirectory(entries, location.rootPrefix, overridesDir) ||
      ModpackManager.hasOverridesDirectory(entries, location.rootPrefix, CLIENT_OVERRIDES_DIR);
    const info: ModpackInspectInfo = {
      format: 'mcbbs',
      name: ModpackManager.textOrFallback(raw.name, fallbackName),
      version: ModpackManager.safeText(raw.version),
      author: ModpackManager.safeText(raw.author),
      description: ModpackManager.safeText(raw.description),
      minecraftVersion: minecraftVersion,
      loaderType: loader.loaderType,
      loaderVersion: loader.loaderVersion,
      fileCount: remoteFileCount,
      hasOverrides: hasOverrides
    };
    const inspection: ModpackArchiveInspection = {
      info: info,
      entryNames: entries.slice(),
      manifestEntryName: location.entryName,
      manifestRelativePath: location.normalizedName,
      rootPrefix: location.rootPrefix,
      overridesDir: overridesDir,
      mrpackFiles: [],
      mcbbsFiles: files,
      curseForgeFiles: []
    };
    return ResultFactory.success<ModpackArchiveInspection>(inspection);
  }

  private static unsupportedLoaderFailure(
    loaderName: string
  ): CoreResult<ModpackArchiveInspection> {
    return ResultFactory.failure<ModpackArchiveInspection>(
      'MODPACK_UNSUPPORTED_LOADER',
      `暂不支持整合包所需的加载器: ${loaderName}`
    );
  }

  /**
   * Manifest priority: mrpack > mcbbs > manifest.json. Only a root level file
   * or a file inside one top-level wrapper directory is accepted.
   */
  private static locateManifest(entries: string[]): ManifestLocation | undefined {
    const names: string[] = [MRPACK_INDEX_NAME, MCBBS_META_NAME, CURSEFORGE_MANIFEST_NAME];
    const formats: string[] = ['mrpack', 'mcbbs', 'curseforge'];
    for (let n = 0; n < names.length; n++) {
      const baseName: string = names[n];
      let nestedLocation: ManifestLocation | undefined = undefined;
      for (const rawEntry of entries) {
        if (rawEntry === undefined || rawEntry === null || rawEntry.length === 0) {
          continue;
        }
        if (rawEntry.endsWith('/') || rawEntry.endsWith('\\')) {
          continue;
        }
        const normalized: string = ModpackManager.normalizeZipEntryName(rawEntry);
        if (normalized.length === 0 || normalized.charAt(0) === '/' ||
          normalized.endsWith('/') || PathUtils.hasParentTraversal(normalized)) {
          continue;
        }
        const segments: string[] = normalized.split('/');
        if (segments.length < 1 || segments.length > 2) {
          continue;
        }
        if (segments[segments.length - 1].toLowerCase() !== baseName) {
          continue;
        }
        if (segments.length === 2 && segments[0].length === 0) {
          continue;
        }
        const slashIndex: number = normalized.lastIndexOf('/');
        const rootPrefix: string = slashIndex >= 0
          ? normalized.substring(0, slashIndex + 1)
          : '';
        const location: ManifestLocation = {
          format: formats[n],
          entryName: rawEntry,
          normalizedName: normalized,
          rootPrefix: rootPrefix
        };
        if (segments.length === 1) {
          return location;
        }
        if (nestedLocation === undefined) {
          nestedLocation = location;
        }
      }
      if (nestedLocation !== undefined) {
        return nestedLocation;
      }
    }
    return undefined;
  }

  private static hasOverridesDirectory(
    entries: string[],
    rootPrefix: string,
    dirName: string
  ): boolean {
    if (dirName.length === 0) {
      return false;
    }
    const prefix: string = rootPrefix + dirName + '/';
    for (const rawEntry of entries) {
      if (rawEntry === undefined || rawEntry === null || rawEntry.length === 0) {
        continue;
      }
      const normalized: string = ModpackManager.normalizeZipEntryName(rawEntry);
      if (normalized.startsWith(prefix)) {
        return true;
      }
    }
    return false;
  }

  // -------------------------------------------------------------------------
  // Manifest field helpers
  // -------------------------------------------------------------------------

  private static pickPrimaryLoaderId(modLoaders: RawModLoader[] | undefined): string {
    if (modLoaders === undefined || modLoaders === null || !Array.isArray(modLoaders)) {
      return '';
    }
    let firstId: string = '';
    for (const item of modLoaders) {
      if (item === undefined || item === null) {
        continue;
      }
      const id: string = typeof item.id === 'string' ? item.id.trim() : '';
      if (id.length === 0) {
        continue;
      }
      if (firstId.length === 0) {
        firstId = id;
      }
      if (item.primary === true) {
        return id;
      }
    }
    return firstId;
  }

  private static resolveLoaderId(rawId: string): LoaderResolution {
    const id: string = rawId.trim();
    if (id.length === 0) {
      return { loaderType: ModLoaderType.VANILLA, loaderVersion: '', unsupportedName: '' };
    }
    const lower: string = id.toLowerCase();
    if (lower.startsWith('fabric')) {
      return {
        loaderType: ModLoaderType.FABRIC,
        loaderVersion: ModpackManager.trimLoaderSeparator(id.substring(6)),
        unsupportedName: ''
      };
    }
    if (lower.startsWith('neoforge')) {
      return {
        loaderType: ModLoaderType.NEOFORGE,
        loaderVersion: ModpackManager.trimLoaderSeparator(id.substring(8)),
        unsupportedName: ''
      };
    }
    if (lower.startsWith('forge')) {
      return {
        loaderType: ModLoaderType.FORGE,
        loaderVersion: ModpackManager.trimLoaderSeparator(id.substring(5)),
        unsupportedName: ''
      };
    }
    if (lower.startsWith('quilt')) {
      return { loaderType: ModLoaderType.UNKNOWN, loaderVersion: '', unsupportedName: 'quilt' };
    }
    // 未知加载器按任务要求归为 VANILLA（后续导入仍可安装原版）。
    return { loaderType: ModLoaderType.VANILLA, loaderVersion: '', unsupportedName: '' };
  }

  private static resolveModrinthLoader(
    dependencies: Record<string, string> | undefined
  ): LoaderResolution {
    if (dependencies === undefined || dependencies === null) {
      return { loaderType: ModLoaderType.VANILLA, loaderVersion: '', unsupportedName: '' };
    }
    const fabric: string | undefined = dependencies['fabric-loader'];
    if (fabric !== undefined && fabric !== null) {
      return {
        loaderType: ModLoaderType.FABRIC,
        loaderVersion: typeof fabric === 'string' ? fabric.trim() : '',
        unsupportedName: ''
      };
    }
    const quilt: string | undefined = dependencies['quilt-loader'];
    if (quilt !== undefined && quilt !== null) {
      return { loaderType: ModLoaderType.UNKNOWN, loaderVersion: '', unsupportedName: 'quilt' };
    }
    const neoforge: string | undefined = dependencies['neoforge'];
    if (neoforge !== undefined && neoforge !== null) {
      return {
        loaderType: ModLoaderType.NEOFORGE,
        loaderVersion: typeof neoforge === 'string' ? neoforge.trim() : '',
        unsupportedName: ''
      };
    }
    const forge: string | undefined = dependencies['forge'];
    if (forge !== undefined && forge !== null) {
      return {
        loaderType: ModLoaderType.FORGE,
        loaderVersion: typeof forge === 'string' ? forge.trim() : '',
        unsupportedName: ''
      };
    }
    return { loaderType: ModLoaderType.VANILLA, loaderVersion: '', unsupportedName: '' };
  }

  private static readDependency(
    dependencies: Record<string, string> | undefined,
    key: string
  ): string {
    if (dependencies === undefined || dependencies === null) {
      return '';
    }
    const value: string = dependencies[key];
    return typeof value === 'string' ? value.trim() : '';
  }

  private static trimLoaderSeparator(raw: string): string {
    let value: string = raw.trim();
    while (value.length > 0 &&
      (value.charAt(0) === '-' || value.charAt(0) === ':')) {
      value = value.substring(1);
    }
    return value.trim();
  }

  private static resolveOverridesDirectory(raw: string | undefined): string {
    if (raw === undefined || raw === null) {
      return DEFAULT_OVERRIDES_DIR;
    }
    let value: string = raw.trim().split('\\').join('/');
    if (value.length === 0) {
      return DEFAULT_OVERRIDES_DIR;
    }
    while (value.startsWith('./')) {
      value = value.substring(2);
    }
    if (value.length === 0 || value.charAt(0) === '/' || value.indexOf('\0') >= 0) {
      return '';
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (value.length === 0 || PathUtils.hasParentTraversal(value)) {
      return '';
    }
    const normalized: string = PathUtils.normalize(value);
    if (normalized === '.' || normalized === '..' || normalized.startsWith('../') ||
      PathUtils.isAbsolute(normalized)) {
      return '';
    }
    return normalized;
  }

  private static safeText(value: string | undefined): string {
    return typeof value === 'string' ? value.trim() : '';
  }

  private static textOrFallback(value: string | undefined, fallback: string): string {
    const text: string = ModpackManager.safeText(value);
    return text.length > 0 ? text : fallback;
  }

  private static derivePackName(archivePath: string): string {
    let base: string = PathUtils.basename(archivePath.trim());
    const lower: string = base.toLowerCase();
    if (lower.endsWith('.mrpack')) {
      base = base.substring(0, base.length - 7);
    } else if (lower.endsWith('.zip')) {
      base = base.substring(0, base.length - 4);
    }
    const trimmed: string = base.trim();
    return trimmed.length > 0 ? trimmed : 'Modpack';
  }

  private static normalizeZipEntryName(entryName: string): string {
    let normalized: string = entryName.split('\\').join('/');
    while (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    return normalized;
  }

  // -------------------------------------------------------------------------
  // Import
  // -------------------------------------------------------------------------

  private async doImportModpack(
    archivePath: string,
    customInstanceName: string,
    token: CancellationToken | undefined,
    onProgress: ProgressListener | undefined
  ): Promise<CoreResult<ModpackImportReport>> {
    const warnings: string[] = [];
    const inspectionResult: CoreResult<ModpackArchiveInspection> =
      await this.inspectArchive(archivePath);
    if (!inspectionResult.ok || inspectionResult.data === undefined) {
      return ModpackManager.copyFailure<ModpackImportReport>(
        inspectionResult,
        'MODPACK_INSPECT_FAILED',
        `解析整合包失败: ${archivePath}`
      );
    }
    const inspection: ModpackArchiveInspection = inspectionResult.data;
    const info: ModpackInspectInfo = inspection.info;

    const minecraftVersion: string = info.minecraftVersion.trim();
    if (minecraftVersion.length === 0) {
      return ResultFactory.failure<ModpackImportReport>(
        'MODPACK_MISSING_MINECRAFT_VERSION',
        '整合包清单缺少 Minecraft 版本'
      );
    }
    if (!GameInstallTask.isSafeVersionId(minecraftVersion)) {
      return ResultFactory.failure<ModpackImportReport>(
        'MODPACK_INVALID_MINECRAFT_VERSION',
        `Minecraft 版本非法: ${info.minecraftVersion}`
      );
    }
    const loaderType: ModLoaderType = info.loaderType;
    if (!ModpackManager.isSupportedLoader(loaderType)) {
      return ResultFactory.failure<ModpackImportReport>(
        'MODPACK_UNSUPPORTED_LOADER',
        `暂不支持整合包加载器: ${loaderType}`
      );
    }
    const loaderVersion: string = info.loaderVersion.trim();
    if (loaderType !== ModLoaderType.VANILLA && loaderVersion.length === 0) {
      return ResultFactory.failure<ModpackImportReport>(
        'MODPACK_MISSING_LOADER_VERSION',
        `整合包清单缺少 ${loaderType} 加载器版本`
      );
    }
    if (ModpackManager.isCancelled(token)) {
      return ModpackManager.cancelledImportResult();
    }

    const trimmedCustomName: string =
      typeof customInstanceName === 'string' ? customInstanceName.trim() : '';
    let tempDir: string = '';
    let newInstanceDirForCleanup: string = '';
    let succeeded: boolean = false;
    try {
      const tempResult: CoreResult<string> = await this.createTempDir('import');
      if (!tempResult.ok || tempResult.data === undefined) {
        return ModpackManager.copyFailure<ModpackImportReport>(
          tempResult,
          'MODPACK_TEMP_DIR_FAILED',
          '创建整合包临时目录失败'
        );
      }
      tempDir = tempResult.data;

      const extractResult: CoreResult<boolean> =
        await this.extractArchive(archivePath, inspection, tempDir, warnings);
      if (!extractResult.ok) {
        return ModpackManager.copyFailure<ModpackImportReport>(
          extractResult,
          'MODPACK_EXTRACT_FAILED',
          `解压整合包失败: ${archivePath}`
        );
      }
      if (ModpackManager.isCancelled(token)) {
        return ModpackManager.cancelledImportResult();
      }

      const extractedManifest: string | undefined =
        PathUtils.tryResolveWithin(tempDir, inspection.manifestRelativePath);
      if (extractedManifest === undefined ||
        !ModpackManager.isPlainFile(extractedManifest)) {
        return ResultFactory.failure<ModpackImportReport>(
          'MODPACK_MANIFEST_MISSING',
          '解压后未找到整合包清单',
          inspection.manifestRelativePath
        );
      }
      const manifestRoot: string = PathUtils.dirname(extractedManifest);

      const baseResult: CoreResult<boolean> = await this.installBaseGameIfNeeded(
        minecraftVersion, token, onProgress, warnings
      );
      if (!baseResult.ok) {
        if (ModpackManager.isCancelled(token)) {
          return ModpackManager.cancelledImportResult();
        }
        return ModpackManager.copyFailure<ModpackImportReport>(
          baseResult,
          'MODPACK_BASE_INSTALL_FAILED',
          `安装基础 Minecraft ${minecraftVersion} 失败`
        );
      }
      if (ModpackManager.isCancelled(token)) {
        return ModpackManager.cancelledImportResult();
      }

      // 分配必须在基础版安装之后完成：这样 customInstanceName 恰好等于
      // Minecraft 版本时也能通过目录存在检查自动得到唯一 ID。
      const versionsDir: string = PathUtils.join(this.minecraftDir, 'versions');
      const instanceId: string =
        this.allocateInstanceId(trimmedCustomName, info.name, minecraftVersion);
      const instanceName: string = trimmedCustomName.length > 0
        ? trimmedCustomName
        : (info.name.trim().length > 0 ? info.name.trim() : instanceId);
      let actualInstanceId: string = instanceId;
      let instanceDir: string = PathUtils.join(versionsDir, instanceId);

      if (loaderType === ModLoaderType.VANILLA) {
        newInstanceDirForCleanup = instanceDir;
        const vanillaResult: CoreResult<boolean> =
          await this.setupVanillaInstance(minecraftVersion, instanceId);
        if (!vanillaResult.ok) {
          if (ModpackManager.isCancelled(token)) {
            return ModpackManager.cancelledImportResult();
          }
          return ModpackManager.copyFailure<ModpackImportReport>(
            vanillaResult,
            'MODPACK_VANILLA_INSTANCE_FAILED',
            `创建隔离的原版实例失败: ${instanceId}`
          );
        }
      } else {
        // 安装器可能先创建目录再失败，因此提前登记清理目标。
        newInstanceDirForCleanup = instanceDir;
        const loaderResult: CoreResult<string> = await this.installLoader(
          minecraftVersion, loaderType, loaderVersion, instanceId, token, onProgress, warnings
        );
        if (!loaderResult.ok || loaderResult.data === undefined) {
          if (ModpackManager.isCancelled(token)) {
            return ModpackManager.cancelledImportResult();
          }
          return ModpackManager.copyFailure<ModpackImportReport>(
            loaderResult,
            'MODPACK_LOADER_INSTALL_FAILED',
            `安装 ${loaderType} ${loaderVersion} 失败`
          );
        }
        const reportedId: string = loaderResult.data.trim();
        if (reportedId.length === 0 || !GameInstallTask.isSafeVersionId(reportedId)) {
          return ResultFactory.failure<ModpackImportReport>(
            'MODPACK_LOADER_INSTALL_FAILED',
            `加载器安装器返回了非法的版本 ID: ${loaderResult.data}`
          );
        }
        actualInstanceId = reportedId;
        instanceDir = PathUtils.join(versionsDir, actualInstanceId);
        newInstanceDirForCleanup = instanceDir;
        const installedJsonPath: string =
          PathUtils.join(instanceDir, actualInstanceId + '.json');
        if (!ModpackManager.isPlainFile(installedJsonPath)) {
          return ResultFactory.failure<ModpackImportReport>(
            'MODPACK_LOADER_INSTALL_FAILED',
            `加载器安装后未找到版本 JSON: ${actualInstanceId}`
          );
        }
      }
      if (ModpackManager.isCancelled(token)) {
        return ModpackManager.cancelledImportResult();
      }

      const ensureInstance: CoreResult<boolean> = await FileSystemHelper.ensureDir(instanceDir);
      if (!ensureInstance.ok) {
        return ModpackManager.copyFailure<ModpackImportReport>(
          ensureInstance,
          'MODPACK_INSTANCE_DIR_FAILED',
          `创建实例目录失败: ${instanceDir}`
        );
      }

      const plan: RemoteDownloadPlan = ModpackManager.buildRemoteDownloadPlan(
        inspection, instanceDir, actualInstanceId, warnings
      );
      let downloadedFiles: number = 0;
      let skippedRemoteFiles: number = plan.skippedCount;
      let failedFiles: number = plan.invalidCount;
      if (plan.tasks.length > 0) {
        if (ModpackManager.isCancelled(token)) {
          return ModpackManager.cancelledImportResult();
        }
        const batchResult: CoreResult<DownloadBatchReport> =
          await this.scheduler.downloadBatch(
            'modpack-import-' + actualInstanceId + '-files',
            `下载整合包「${info.name}」的远程文件`,
            plan.tasks,
            MODPACK_DOWNLOAD_OPTIONS,
            token,
            onProgress
          );
        if (!batchResult.ok || batchResult.data === undefined) {
          if (ModpackManager.isCancelled(token)) {
            return ModpackManager.cancelledImportResult();
          }
          failedFiles += plan.tasks.length;
          warnings.push(
            `远程文件下载批次失败（${plan.tasks.length} 个文件）: ` +
            ModpackManager.errorText(batchResult)
          );
        } else {
          const batchReport: DownloadBatchReport = batchResult.data;
          downloadedFiles += batchReport.succeededFiles;
          skippedRemoteFiles += batchReport.skippedFiles;
          const batchFailedItems: DownloadTaskItem[] =
            batchReport.failedItems !== undefined && batchReport.failedItems !== null
              ? batchReport.failedItems
              : [];
          failedFiles += batchFailedItems.length;
          ModpackManager.appendDownloadFailureWarnings(warnings, batchFailedItems);
        }
      }
      if (ModpackManager.isCancelled(token)) {
        return ModpackManager.cancelledImportResult();
      }

      // overrides 在远程文件之后覆盖，保证整合包内随包文件优先。
      const overridesCopied: number = await this.copyOverridesFromExtraction(
        tempDir, manifestRoot, inspection, instanceDir, warnings
      );
      if (ModpackManager.isCancelled(token)) {
        return ModpackManager.cancelledImportResult();
      }

      const importReport: ModpackImportReport = {
        instanceId: actualInstanceId,
        instanceName: instanceName,
        format: info.format,
        minecraftVersion: minecraftVersion,
        loaderType: loaderType,
        loaderVersion: loaderVersion,
        downloadedFiles: downloadedFiles,
        skippedRemoteFiles: skippedRemoteFiles,
        failedFiles: failedFiles,
        overridesCopied: overridesCopied,
        warnings: warnings.slice()
      };
      succeeded = true;
      return ResultFactory.success<ModpackImportReport>(importReport);
    } finally {
      if (tempDir.length > 0) {
        const tempCleanup: CoreResult<boolean> = await FileSystemHelper.removeRecursive(tempDir);
        if (!tempCleanup.ok) {
          HmclLogger.getInstance().warn(
            LOG_TAG,
            `清理整合包临时目录失败: ${tempDir} (${ModpackManager.errorText(tempCleanup)})`
          );
        }
      }
      if (!succeeded && newInstanceDirForCleanup.length > 0) {
        const instanceCleanup: CoreResult<boolean> =
          await FileSystemHelper.removeRecursive(newInstanceDirForCleanup);
        if (!instanceCleanup.ok) {
          HmclLogger.getInstance().warn(
            LOG_TAG,
            `回滚未完成的实例目录失败: ${newInstanceDirForCleanup} ` +
            `(${ModpackManager.errorText(instanceCleanup)})`
          );
        }
      }
    }
  }

  /**
   * Install the vanilla base version only when either its JSON or client JAR
   * is missing. Partial failures reported as failedItems are converted into
   * warnings so the caller can continue (as required for modpack import).
   */
  private async installBaseGameIfNeeded(
    minecraftVersion: string,
    token: CancellationToken | undefined,
    onProgress: ProgressListener | undefined,
    warnings: string[]
  ): Promise<CoreResult<boolean>> {
    const baseDir: string = PathUtils.join(this.minecraftDir, 'versions', minecraftVersion);
    const baseJsonPath: string = PathUtils.join(baseDir, minecraftVersion + '.json');
    const baseJarPath: string = PathUtils.join(baseDir, minecraftVersion + '.jar');
    if (FileSystemHelper.isFileSync(baseJsonPath) &&
      FileSystemHelper.isFileSync(baseJarPath)) {
      return ResultFactory.success<boolean>(false);
    }
    if (ModpackManager.isCancelled(token)) {
      return ResultFactory.failure<boolean>('MODPACK_CANCELLED', '已取消整合包导入');
    }

    const versionListService: VersionListService = new VersionListService(this.provider);
    const manifestResult: CoreResult<VersionManifest> =
      await versionListService.getVersionManifest();
    if (!manifestResult.ok || manifestResult.data === undefined) {
      return ModpackManager.copyFailure<boolean>(
        manifestResult,
        'MODPACK_VERSION_MANIFEST_FAILED',
        '获取 Minecraft 版本清单失败'
      );
    }
    let matchedVersion: VersionSummary | undefined = undefined;
    for (const version of manifestResult.data.versions) {
      if (version !== undefined && version !== null && version.id === minecraftVersion) {
        matchedVersion = version;
        break;
      }
    }
    if (matchedVersion === undefined) {
      return ResultFactory.failure<boolean>(
        'MODPACK_VERSION_NOT_FOUND',
        `未在版本清单中找到 Minecraft ${minecraftVersion}`
      );
    }

    const installTask: GameInstallTask =
      new GameInstallTask(this.minecraftDir, this.provider, this.scheduler);
    const installResult: CoreResult<GameInstallReport> =
      await installTask.installVersion(matchedVersion, MODPACK_DOWNLOAD_OPTIONS, token, onProgress);
    if (!installResult.ok || installResult.data === undefined) {
      return ModpackManager.copyFailure<boolean>(
        installResult,
        'MODPACK_BASE_INSTALL_FAILED',
        `安装基础 Minecraft ${minecraftVersion} 失败`
      );
    }
    const installReport: GameInstallReport = installResult.data;
    if (installReport.warnings !== undefined && Array.isArray(installReport.warnings)) {
      for (const warning of installReport.warnings) {
        if (typeof warning === 'string' && warning.trim().length > 0) {
          warnings.push(warning.trim());
        }
      }
    }
    ModpackManager.appendFailedInstallWarnings(
      warnings, '基础 Minecraft 安装', installReport.failedItems
    );
    HmclLogger.getInstance().info(
      LOG_TAG,
      `基础 Minecraft ${minecraftVersion} 安装完成: 成功 ${installReport.succeededFiles}, ` +
      `跳过 ${installReport.skippedFiles}, 失败 ${installReport.failedItems.length}`
    );
    return ResultFactory.success<boolean>(true);
  }

  /**
   * Create an isolated vanilla copy under versions/<instanceId> and rewrite
   * the copied JSON's id. The original versions/<mc> directory is not used as
   * the instance gameDir.
   */
  private async setupVanillaInstance(
    minecraftVersion: string,
    instanceId: string
  ): Promise<CoreResult<boolean>> {
    const versionsDir: string = PathUtils.join(this.minecraftDir, 'versions');
    const sourceDir: string = PathUtils.join(versionsDir, minecraftVersion);
    const targetDir: string = PathUtils.join(versionsDir, instanceId);
    const ensureTarget: CoreResult<boolean> = await FileSystemHelper.ensureDir(targetDir);
    if (!ensureTarget.ok) {
      return ModpackManager.copyFailure<boolean>(
        ensureTarget,
        'MODPACK_INSTANCE_DIR_FAILED',
        `创建隔离实例目录失败: ${targetDir}`
      );
    }
    const sourceJsonPath: string = PathUtils.join(sourceDir, minecraftVersion + '.json');
    const sourceJarPath: string = PathUtils.join(sourceDir, minecraftVersion + '.jar');
    const targetJsonPath: string = PathUtils.join(targetDir, instanceId + '.json');
    const targetJarPath: string = PathUtils.join(targetDir, instanceId + '.jar');
    const jsonCopy: CoreResult<boolean> =
      await FileSystemHelper.copyFile(sourceJsonPath, targetJsonPath, true);
    if (!jsonCopy.ok) {
      return ModpackManager.copyFailure<boolean>(
        jsonCopy,
        'MODPACK_INSTANCE_COPY_FAILED',
        `复制原版版本 JSON 失败: ${sourceJsonPath} -> ${targetJsonPath}`
      );
    }
    const jarCopy: CoreResult<boolean> =
      await FileSystemHelper.copyFile(sourceJarPath, targetJarPath, true);
    if (!jarCopy.ok) {
      return ModpackManager.copyFailure<boolean>(
        jarCopy,
        'MODPACK_INSTANCE_COPY_FAILED',
        `复制原版客户端 JAR 失败: ${sourceJarPath} -> ${targetJarPath}`
      );
    }
    const jsonTextResult: CoreResult<string> = await FileSystemHelper.readText(targetJsonPath);
    if (!jsonTextResult.ok || jsonTextResult.data === undefined) {
      return ModpackManager.copyFailure<boolean>(
        jsonTextResult,
        'MODPACK_INSTANCE_COPY_FAILED',
        `读取实例版本 JSON 失败: ${targetJsonPath}`
      );
    }
    let versionJson: MinecraftVersionJson;
    try {
      versionJson = JSON.parse(jsonTextResult.data) as MinecraftVersionJson;
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'MODPACK_VERSION_JSON_PARSE_FAILED',
        `实例版本 JSON 解析失败: ${targetJsonPath}`,
        ModpackManager.describeError(error as Object)
      );
    }
    if (versionJson === undefined || versionJson === null || Array.isArray(versionJson) ||
      typeof versionJson.id !== 'string') {
      return ResultFactory.failure<boolean>(
        'MODPACK_VERSION_JSON_PARSE_FAILED',
        `实例版本 JSON 格式无效: ${targetJsonPath}`
      );
    }
    versionJson.id = instanceId;
    const writeResult: CoreResult<boolean> =
      await FileSystemHelper.writeText(targetJsonPath, JSON.stringify(versionJson));
    if (!writeResult.ok) {
      return ModpackManager.copyFailure<boolean>(
        writeResult,
        'MODPACK_INSTANCE_COPY_FAILED',
        `重写实例版本 JSON 失败: ${targetJsonPath}`
      );
    }
    return ResultFactory.success<boolean>(true);
  }

  private async installLoader(
    minecraftVersion: string,
    loaderType: ModLoaderType,
    loaderVersion: string,
    instanceId: string,
    token: CancellationToken | undefined,
    onProgress: ProgressListener | undefined,
    warnings: string[]
  ): Promise<CoreResult<string>> {
    if (loaderType === ModLoaderType.FABRIC) {
      const installer: FabricInstaller =
        new FabricInstaller(this.minecraftDir, this.provider, this.scheduler);
      const installResult = await installer.installFabric(
        minecraftVersion, loaderVersion, instanceId, token, onProgress
      );
      if (!installResult.ok || installResult.data === undefined) {
        return ModpackManager.copyFailure<string>(
          installResult,
          'MODPACK_LOADER_INSTALL_FAILED',
          `安装 Fabric ${loaderVersion} 失败`
        );
      }
      ModpackManager.appendFailedInstallWarnings(
        warnings, 'Fabric 依赖安装', installResult.data.failedItems
      );
      return ResultFactory.success<string>(installResult.data.versionId);
    }
    if (loaderType === ModLoaderType.FORGE) {
      const installer: ForgeInstaller =
        new ForgeInstaller(this.minecraftDir, this.provider, this.scheduler);
      const installResult = await installer.installForge(
        minecraftVersion, loaderVersion, instanceId, token, onProgress
      );
      if (!installResult.ok || installResult.data === undefined) {
        return ModpackManager.copyFailure<string>(
          installResult,
          'MODPACK_LOADER_INSTALL_FAILED',
          `安装 Forge ${loaderVersion} 失败`
        );
      }
      ModpackManager.appendFailedInstallWarnings(
        warnings, 'Forge 依赖安装', installResult.data.failedItems
      );
      return ResultFactory.success<string>(installResult.data.versionId);
    }
    if (loaderType === ModLoaderType.NEOFORGE) {
      const installer: NeoForgeInstaller =
        new NeoForgeInstaller(this.minecraftDir, this.provider, this.scheduler);
      const installResult = await installer.installNeoForge(
        minecraftVersion, loaderVersion, instanceId, token, onProgress
      );
      if (!installResult.ok || installResult.data === undefined) {
        return ModpackManager.copyFailure<string>(
          installResult,
          'MODPACK_LOADER_INSTALL_FAILED',
          `安装 NeoForge ${loaderVersion} 失败`
        );
      }
      ModpackManager.appendFailedInstallWarnings(
        warnings, 'NeoForge 依赖安装', installResult.data.failedItems
      );
      return ResultFactory.success<string>(installResult.data.versionId);
    }
    return ResultFactory.failure<string>(
      'MODPACK_UNSUPPORTED_LOADER',
      `暂不支持整合包加载器: ${loaderType}`
    );
  }

  private async createTempDir(prefix: string): Promise<CoreResult<string>> {
    const tmpRoot: string = PathUtils.join(this.minecraftDir, MODPACK_TMP_ROOT);
    const rootResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(tmpRoot);
    if (!rootResult.ok) {
      return ModpackManager.copyFailure<string>(
        rootResult,
        'MODPACK_TEMP_DIR_FAILED',
        `创建临时根目录失败: ${tmpRoot}`
      );
    }
    const timestamp: number = Date.now();
    for (let attempt = 0; attempt < 100; attempt++) {
      const suffix: string = attempt === 0 ? '' : `-${attempt}`;
      const candidate: string = PathUtils.join(tmpRoot, `${prefix}-${timestamp}${suffix}`);
      if (FileSystemHelper.existsSync(candidate)) {
        continue;
      }
      const createResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(candidate);
      if (!createResult.ok) {
        return ModpackManager.copyFailure<string>(
          createResult,
          'MODPACK_TEMP_DIR_FAILED',
          `创建临时目录失败: ${candidate}`
        );
      }
      if (createResult.data === true) {
        return ResultFactory.success<string>(candidate);
      }
    }
    return ResultFactory.failure<string>(
      'MODPACK_TEMP_DIR_FAILED',
      '无法创建唯一的整合包临时目录'
    );
  }

  // -------------------------------------------------------------------------
  // Archive extraction (zlib first, pure ZIP reader as fallback)
  // -------------------------------------------------------------------------

  private async extractArchive(
    archivePath: string,
    inspection: ModpackArchiveInspection,
    extractDir: string,
    warnings: string[]
  ): Promise<CoreResult<boolean>> {
    const ensureResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(extractDir);
    if (!ensureResult.ok) {
      return ModpackManager.copyFailure<boolean>(
        ensureResult,
        'MODPACK_EXTRACT_DIR_FAILED',
        `创建解压目录失败: ${extractDir}`
      );
    }

    let zlibSucceeded: boolean = false;
    try {
      await zlib.decompressFile(archivePath, extractDir, MODPACK_DECOMPRESS_OPTIONS);
      zlibSucceeded = true;
    } catch (error) {
      HmclLogger.getInstance().warn(
        LOG_TAG,
        `系统 zlib 解压失败，回退到内置 ZIP 解压: ${ModpackManager.describeError(error as Object)}`
      );
    }
    if (zlibSucceeded) {
      const manifestPath: string | undefined =
        PathUtils.tryResolveWithin(extractDir, inspection.manifestRelativePath);
      if (manifestPath !== undefined && ModpackManager.isPlainFile(manifestPath)) {
        return ResultFactory.success<boolean>(true);
      }
      HmclLogger.getInstance().warn(
        LOG_TAG,
        '系统解压完成但未找到清单，回退到内置 ZIP 解压'
      );
    }

    // 清理 zlib 可能留下的半成品目录，再用 ZipMetadataReader 逐条写出。
    const cleanupResult: CoreResult<boolean> = await FileSystemHelper.removeRecursive(extractDir);
    if (!cleanupResult.ok) {
      return ModpackManager.copyFailure<boolean>(
        cleanupResult,
        'MODPACK_EXTRACT_DIR_FAILED',
        `清理解压目录失败: ${extractDir}`
      );
    }
    const recreateResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(extractDir);
    if (!recreateResult.ok) {
      return ModpackManager.copyFailure<boolean>(
        recreateResult,
        'MODPACK_EXTRACT_DIR_FAILED',
        `重建解压目录失败: ${extractDir}`
      );
    }
    const manualResult: CoreResult<boolean> =
      await this.writeEntriesManually(archivePath, inspection.entryNames, extractDir, warnings);
    if (!manualResult.ok) {
      return ModpackManager.copyFailure<boolean>(
        manualResult,
        'MODPACK_EXTRACT_FAILED',
        `内置 ZIP 解压失败: ${archivePath}`
      );
    }
    const manifestAfterFallback: string | undefined =
      PathUtils.tryResolveWithin(extractDir, inspection.manifestRelativePath);
    if (manifestAfterFallback === undefined ||
      !ModpackManager.isPlainFile(manifestAfterFallback)) {
      return ResultFactory.failure<boolean>(
        'MODPACK_EXTRACT_FAILED',
        'ZIP 解压完成但未找到整合包清单'
      );
    }
    return ResultFactory.success<boolean>(true);
  }

  private static yieldToEventLoop(): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => {
        resolve();
      }, 0);
    });
  }

  private async writeEntriesManually(
    archivePath: string,
    entryNames: string[],
    extractDir: string,
    warnings: string[]
  ): Promise<CoreResult<boolean>> {
    const normalizedRoot: string = PathUtils.normalize(extractDir);
    let unsafeSkipped: number = 0;
    let lastYield: number = Date.now();
    for (const rawName of entryNames) {
      if (Date.now() - lastYield >= 16) {
        await ModpackManager.yieldToEventLoop();
        lastYield = Date.now();
      }
      if (typeof rawName !== 'string' || rawName.length === 0) {
        continue;
      }
      // 只需要写出文件；目录由 writeBytes 自动创建父目录。
      if (rawName.endsWith('/') || rawName.endsWith('\\')) {
        continue;
      }
      const targetPath: string | undefined = PathUtils.tryResolveWithin(extractDir, rawName);
      if (targetPath === undefined || targetPath === normalizedRoot) {
        unsafeSkipped += 1;
        continue;
      }
      const bytesResult: CoreResult<Uint8Array | undefined> =
        await ZipMetadataReader.readEntryBytes(archivePath, rawName);
      if (!bytesResult.ok) {
        return ModpackManager.copyFailure<boolean>(
          bytesResult,
          'MODPACK_EXTRACT_FAILED',
          `读取 ZIP 条目失败: ${rawName}`
        );
      }
      if (bytesResult.data === undefined) {
        return ResultFactory.failure<boolean>(
          'MODPACK_EXTRACT_FAILED',
          `ZIP 条目不存在: ${rawName}`
        );
      }
      const writeResult: CoreResult<boolean> =
        await FileSystemHelper.writeBytes(targetPath, bytesResult.data);
      if (!writeResult.ok) {
        return ModpackManager.copyFailure<boolean>(
          writeResult,
          'MODPACK_EXTRACT_FAILED',
          `写入解压文件失败: ${rawName}`
        );
      }
    }
    if (unsafeSkipped > 0) {
      warnings.push(`解压时跳过了 ${unsafeSkipped} 个不安全的 ZIP 条目`);
    }
    return ResultFactory.success<boolean>(true);
  }

  // -------------------------------------------------------------------------
  // Remote file download planning
  // -------------------------------------------------------------------------

  private static buildRemoteDownloadPlan(
    inspection: ModpackArchiveInspection,
    instanceDir: string,
    instanceId: string,
    warnings: string[]
  ): RemoteDownloadPlan {
    if (inspection.info.format === 'mrpack') {
      return ModpackManager.buildMrpackDownloadPlan(
        inspection.mrpackFiles, instanceDir, instanceId, warnings
      );
    }
    if (inspection.info.format === 'mcbbs') {
      return ModpackManager.buildMcbbsDownloadPlan(
        inspection.mcbbsFiles, instanceDir, instanceId, warnings
      );
    }
    if (inspection.info.format === 'curseforge') {
      return ModpackManager.buildCurseForgeDownloadPlan(
        inspection.curseForgeFiles, instanceDir, instanceId, warnings
      );
    }
    return { tasks: [], skippedCount: 0, invalidCount: 0 };
  }

  private static buildMrpackDownloadPlan(
    files: ModrinthFileEntry[],
    instanceDir: string,
    instanceId: string,
    warnings: string[]
  ): RemoteDownloadPlan {
    const tasks: DownloadTaskItem[] = [];
    let skippedCount: number = 0;
    let invalidCount: number = 0;
    let unsupportedCount: number = 0;
    let missingUrlCount: number = 0;
    for (let i = 0; i < files.length; i++) {
      const file: ModrinthFileEntry = files[i];
      if (file === undefined || file === null) {
        invalidCount += 1;
        continue;
      }
      let envClient: string = '';
      if (file.env !== undefined && file.env !== null && typeof file.env.client === 'string') {
        envClient = file.env.client.trim().toLowerCase();
      }
      if (envClient === 'unsupported') {
        unsupportedCount += 1;
        skippedCount += 1;
        continue;
      }
      const destinationPath: string | undefined =
        ModpackManager.resolveRemoteDestination(instanceDir, file.path);
      if (destinationPath === undefined) {
        invalidCount += 1;
        continue;
      }
      const urls: string[] = ModpackManager.normalizeHttpUrls(file.downloads, undefined);
      if (urls.length === 0) {
        missingUrlCount += 1;
        skippedCount += 1;
        continue;
      }
      const task: DownloadTaskItem = {
        id: 'modpack-file:' + instanceId + ':' + i,
        url: urls[0],
        destinationPath: destinationPath
      };
      if (urls.length > 1) {
        task.fallbackUrls = urls.slice(1);
      }
      if (file.hashes !== undefined && file.hashes !== null) {
        const sha1: string = typeof file.hashes.sha1 === 'string'
          ? file.hashes.sha1.trim().toLowerCase()
          : '';
        if (sha1.length > 0) {
          task.expectedSha1 = sha1;
        }
      }
      if (typeof file.fileSize === 'number' && file.fileSize >= 0) {
        task.expectedSize = Math.floor(file.fileSize);
      }
      tasks.push(task);
    }
    if (unsupportedCount > 0) {
      warnings.push(`已跳过 ${unsupportedCount} 个客户端不支持（env.client=unsupported）的远程文件`);
    }
    if (missingUrlCount > 0) {
      warnings.push(`有 ${missingUrlCount} 个远程文件缺少可用的下载地址，已跳过`);
    }
    if (invalidCount > 0) {
      warnings.push(`有 ${invalidCount} 个远程文件路径缺失或不安全，未能下载`);
    }
    return { tasks: tasks, skippedCount: skippedCount, invalidCount: invalidCount };
  }

  private static buildMcbbsDownloadPlan(
    files: McbbsFileEntry[],
    instanceDir: string,
    instanceId: string,
    warnings: string[]
  ): RemoteDownloadPlan {
    const tasks: DownloadTaskItem[] = [];
    let skippedCount: number = 0;
    let invalidCount: number = 0;
    let missingUrlCount: number = 0;
    for (let i = 0; i < files.length; i++) {
      const file: McbbsFileEntry = files[i];
      if (file === undefined || file === null) {
        invalidCount += 1;
        continue;
      }
      const destinationPath: string | undefined =
        ModpackManager.resolveRemoteDestination(instanceDir, file.path);
      if (destinationPath === undefined) {
        invalidCount += 1;
        continue;
      }
      const urls: string[] = ModpackManager.normalizeHttpUrls(file.urls, file.url);
      if (urls.length === 0) {
        const entryType: string = typeof file.type === 'string'
          ? file.type.trim().toLowerCase()
          : '';
        if (entryType === 'addon') {
          continue;
        }
        missingUrlCount += 1;
        skippedCount += 1;
        continue;
      }
      const task: DownloadTaskItem = {
        id: 'modpack-file:' + instanceId + ':' + i,
        url: urls[0],
        destinationPath: destinationPath
      };
      if (urls.length > 1) {
        task.fallbackUrls = urls.slice(1);
      }
      if (typeof file.sha1 === 'string' && file.sha1.trim().length > 0) {
        task.expectedSha1 = file.sha1.trim().toLowerCase();
      } else if (typeof file.hash === 'string' && file.hash.trim().length > 0) {
        task.expectedSha1 = file.hash.trim().toLowerCase();
      }
      let expectedSize: number | undefined = undefined;
      if (typeof file.fileSize === 'number' && file.fileSize >= 0) {
        expectedSize = file.fileSize;
      } else if (typeof file.size === 'number' && file.size >= 0) {
        expectedSize = file.size;
      }
      if (expectedSize !== undefined) {
        task.expectedSize = Math.floor(expectedSize);
      }
      tasks.push(task);
    }
    if (missingUrlCount > 0) {
      warnings.push(`有 ${missingUrlCount} 个 mcbbs 远程文件没有可用 URL，已跳过`);
    }
    if (invalidCount > 0) {
      warnings.push(`有 ${invalidCount} 个 mcbbs 远程文件路径缺失或不安全，未能下载`);
    }
    return { tasks: tasks, skippedCount: skippedCount, invalidCount: invalidCount };
  }

  /**
   * CurseForge manifests normally only carry projectID/fileID. Never guess
   * download URLs: files without a direct downloadUrl (and a safe path) are
   * counted as skipped remote files. When a non-standard downloadUrl and path
   * are both present, downloadFile is attempted.
   */
  private static buildCurseForgeDownloadPlan(
    files: CurseForgeFileEntry[],
    instanceDir: string,
    instanceId: string,
    warnings: string[]
  ): RemoteDownloadPlan {
    const tasks: DownloadTaskItem[] = [];
    let skippedCount: number = 0;
    let invalidCount: number = 0;
    for (let i = 0; i < files.length; i++) {
      const file: CurseForgeFileEntry = files[i];
      if (file === undefined || file === null) {
        invalidCount += 1;
        continue;
      }
      const rawUrl: string = typeof file.downloadUrl === 'string'
        ? file.downloadUrl.trim()
        : '';
      const rawPath: string = typeof file.path === 'string' ? file.path.trim() : '';
      if (rawUrl.length === 0 || rawPath.length === 0) {
        skippedCount += 1;
        continue;
      }
      const urls: string[] = ModpackManager.normalizeHttpUrls([rawUrl], undefined);
      if (urls.length === 0) {
        skippedCount += 1;
        continue;
      }
      const destinationPath: string | undefined =
        ModpackManager.resolveRemoteDestination(instanceDir, rawPath);
      if (destinationPath === undefined) {
        invalidCount += 1;
        continue;
      }
      const task: DownloadTaskItem = {
        id: 'modpack-file:' + instanceId + ':' + i,
        url: urls[0],
        destinationPath: destinationPath
      };
      if (typeof file.sha1 === 'string' && file.sha1.trim().length > 0) {
        task.expectedSha1 = file.sha1.trim().toLowerCase();
      }
      if (typeof file.fileSize === 'number' && file.fileSize >= 0) {
        task.expectedSize = Math.floor(file.fileSize);
      }
      tasks.push(task);
    }
    const skippedByManifest: number = skippedCount;
    if (skippedByManifest > 0) {
      warnings.push(
        `CurseForge 清单中有 ${skippedByManifest} 个文件仅提供 projectID/fileID ` +
        '或缺少可用的直接下载地址，已跳过下载（需要后续通过 CurseForge API 解析）'
      );
    }
    if (invalidCount > 0) {
      warnings.push(`有 ${invalidCount} 个 CurseForge 远程文件路径缺失或不安全，未能下载`);
    }
    return { tasks: tasks, skippedCount: skippedCount, invalidCount: invalidCount };
  }

  private static normalizeHttpUrls(
    candidates: string[] | undefined,
    extra: string | undefined
  ): string[] {
    const urls: string[] = [];
    if (candidates !== undefined && candidates !== null && Array.isArray(candidates)) {
      for (const candidate of candidates) {
        if (typeof candidate !== 'string') {
          continue;
        }
        ModpackManager.appendHttpUrl(urls, candidate);
      }
    }
    if (extra !== undefined && extra !== null && typeof extra === 'string') {
      ModpackManager.appendHttpUrl(urls, extra);
    }
    return urls;
  }

  private static appendHttpUrl(urls: string[], candidate: string): void {
    const trimmed: string = candidate.trim();
    if (trimmed.length === 0) {
      return;
    }
    const lower: string = trimmed.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return;
    }
    if (urls.indexOf(trimmed) >= 0) {
      return;
    }
    urls.push(trimmed);
  }

  /**
   * Resolve a manifest-provided relative path against the isolated instance
   * directory. Rejects absolute paths, parent traversal and empty targets.
   */
  private static resolveRemoteDestination(
    instanceDir: string,
    rawPath: string | undefined
  ): string | undefined {
    if (rawPath === undefined || rawPath === null || typeof rawPath !== 'string') {
      return undefined;
    }
    let clean: string = rawPath.trim();
    if (clean.length === 0 || clean.endsWith('/') || clean.endsWith('\\')) {
      return undefined;
    }
    while (clean.startsWith('./')) {
      clean = clean.substring(2);
    }
    if (clean.length === 0 || clean.indexOf('\0') >= 0 ||
      PathUtils.hasParentTraversal(clean) || clean.charAt(0) === '/') {
      return undefined;
    }
    const root: string = PathUtils.normalize(instanceDir);
    const destination: string | undefined = PathUtils.tryResolveWithin(root, clean);
    if (destination === undefined || destination === root) {
      return undefined;
    }
    return destination;
  }

  // -------------------------------------------------------------------------
  // Overrides copying
  // -------------------------------------------------------------------------

  private async copyOverridesFromExtraction(
    tempDir: string,
    manifestRoot: string,
    inspection: ModpackArchiveInspection,
    instanceDir: string,
    warnings: string[]
  ): Promise<number> {
    let copied: number = 0;
    const relativeDirs: string[] = [];
    if (inspection.overridesDir.length === 0) {
      warnings.push('整合包清单中的 overrides 目录名不安全，已跳过该覆盖目录');
    } else {
      relativeDirs.push(inspection.overridesDir);
    }
    if (relativeDirs.indexOf(CLIENT_OVERRIDES_DIR) < 0) {
      // client-overrides 按 Modrinth 语义最后复制，可覆盖 overrides 中的同名文件。
      relativeDirs.push(CLIENT_OVERRIDES_DIR);
    }
    const normalizedRoot: string = PathUtils.normalize(manifestRoot);
    const normalizedTempDir: string = PathUtils.normalize(tempDir);
    for (const relativeDir of relativeDirs) {
      const sourcePath: string | undefined =
        PathUtils.tryResolveWithin(manifestRoot, relativeDir);
      if (sourcePath === undefined) {
        warnings.push(`已跳过不安全的覆盖目录: ${relativeDir}`);
        continue;
      }
      const normalizedSource: string = PathUtils.normalize(sourcePath);
      if (normalizedSource === normalizedRoot ||
        !PathUtils.isWithin(normalizedTempDir, normalizedSource)) {
        warnings.push(`已跳过越界的覆盖目录: ${relativeDir}`);
        continue;
      }
      if (ModpackManager.isSymbolicLinkPath(normalizedSource)) {
        warnings.push(`已跳过符号链接覆盖目录: ${relativeDir}`);
        continue;
      }
      if (!FileSystemHelper.isDirectorySync(normalizedSource)) {
        continue;
      }
      const copyResult: CoreResult<number> =
        await this.copyDirectoryTree(normalizedSource, instanceDir, '', warnings);
      if (!copyResult.ok) {
        warnings.push(
          `复制覆盖目录 ${relativeDir} 失败: ${ModpackManager.errorText(copyResult)}`
        );
        continue;
      }
      if (copyResult.data !== undefined) {
        copied += copyResult.data;
      }
    }
    return copied;
  }

  /**
   * Recursively copy regular files from sourceDir into destRoot/<prefix>.
   * Symbolic links and non-regular files are skipped; destination paths are
   * contained inside destRoot with PathUtils.tryResolveWithin.
   */
  private async copyDirectoryTree(
    sourceDir: string,
    destRoot: string,
    destRelativePrefix: string,
    warnings: string[]
  ): Promise<CoreResult<number>> {
    const listResult: CoreResult<string[]> = await FileSystemHelper.listDir(sourceDir);
    if (!listResult.ok || listResult.data === undefined) {
      return ModpackManager.copyFailure<number>(
        listResult,
        'MODPACK_COPY_LIST_FAILED',
        `读取目录失败: ${sourceDir}`
      );
    }
    const normalizedDestRoot: string = PathUtils.normalize(destRoot);
    let copied: number = 0;
    for (const rawName of listResult.data) {
      if (typeof rawName !== 'string' || rawName.length === 0 ||
        rawName === '.' || rawName === '..' ||
        rawName.indexOf('/') >= 0 || rawName.indexOf('\\') >= 0 ||
        rawName.indexOf('\0') >= 0) {
        continue;
      }
      const sourcePath: string = PathUtils.join(sourceDir, rawName);
      const relativeName: string = destRelativePrefix.length > 0
        ? destRelativePrefix + '/' + rawName
        : rawName;
      let isSymbolicLink: boolean = false;
      let isDirectory: boolean = false;
      let isFile: boolean = false;
      try {
        const stat: fs.Stat = fs.lstatSync(sourcePath);
        isSymbolicLink = stat.isSymbolicLink();
        isDirectory = stat.isDirectory();
        isFile = stat.isFile();
      } catch (error) {
        return ResultFactory.failure<number>(
          'MODPACK_COPY_STAT_FAILED',
          `读取文件状态失败: ${sourcePath}`,
          ModpackManager.describeError(error as Object)
        );
      }
      if (isSymbolicLink) {
        warnings.push(`已跳过符号链接: ${relativeName}`);
        continue;
      }
      if (isDirectory) {
        const subResult: CoreResult<number> =
          await this.copyDirectoryTree(sourcePath, destRoot, relativeName, warnings);
        if (!subResult.ok || subResult.data === undefined) {
          return ModpackManager.copyFailure<number>(
            subResult,
            'MODPACK_COPY_FAILED',
            `复制目录失败: ${relativeName}`
          );
        }
        copied += subResult.data;
      } else if (isFile) {
        const destPath: string | undefined =
          PathUtils.tryResolveWithin(destRoot, relativeName);
        if (destPath === undefined ||
          PathUtils.normalize(destPath) === normalizedDestRoot) {
          return ResultFactory.failure<number>(
            'MODPACK_COPY_UNSAFE_PATH',
            `目标路径不安全: ${relativeName}`
          );
        }
        const copyResult: CoreResult<boolean> =
          await FileSystemHelper.copyFile(sourcePath, destPath, true);
        if (!copyResult.ok) {
          return ModpackManager.copyFailure<number>(
            copyResult,
            'MODPACK_COPY_FAILED',
            `复制文件失败: ${relativeName}`
          );
        }
        copied += 1;
      }
      // 其他类型（FIFO/socket/设备）不复制。
    }
    return ResultFactory.success<number>(copied);
  }

  // -------------------------------------------------------------------------
  // Export
  // -------------------------------------------------------------------------

  private async doExportModpack(
    instance: GameInstance,
    options: ModpackExportOptions,
    outputPath: string
  ): Promise<CoreResult<string>> {
    const format: string =
      typeof options.format === 'string' ? options.format.trim().toLowerCase() : '';
    if (format !== 'hmcl' && format !== 'mrpack') {
      return ResultFactory.failure<string>(
        'MODPACK_EXPORT_UNSUPPORTED_FORMAT',
        `不支持的整合包导出格式: ${options.format}`
      );
    }
    const trimmedOutput: string = outputPath.trim();
    if (trimmedOutput.length === 0) {
      return ResultFactory.failure<string>('MODPACK_EXPORT_INVALID_OUTPUT', '导出路径为空');
    }
    const normalizedOutput: string = PathUtils.normalize(trimmedOutput);
    const outputBaseName: string = PathUtils.basename(normalizedOutput);
    if (normalizedOutput === '/' || outputBaseName.length === 0 ||
      outputBaseName === '.' || outputBaseName === '..') {
      return ResultFactory.failure<string>(
        'MODPACK_EXPORT_INVALID_OUTPUT',
        `导出路径不是有效的文件路径: ${outputPath}`
      );
    }

    const sourceDir: string = PathUtils.normalize(instance.versionDir.trim());
    if (!ModpackManager.isPlainDirectory(sourceDir)) {
      return ResultFactory.failure<string>(
        'MODPACK_EXPORT_INVALID_SOURCE',
        `实例版本目录不存在或不是普通目录: ${instance.versionDir}`
      );
    }

    const tempResult: CoreResult<string> = await this.createTempDir('export');
    if (!tempResult.ok || tempResult.data === undefined) {
      return ModpackManager.copyFailure<string>(
        tempResult,
        'MODPACK_TEMP_DIR_FAILED',
        '创建导出临时目录失败'
      );
    }
    const tempDir: string = tempResult.data;
    const warnings: string[] = [];
    try {
      const overridesRoot: string = PathUtils.join(tempDir, DEFAULT_OVERRIDES_DIR);
      const ensureOverrides: CoreResult<boolean> =
        await FileSystemHelper.ensureDir(overridesRoot);
      if (!ensureOverrides.ok) {
        return ModpackManager.copyFailure<string>(
          ensureOverrides,
          'MODPACK_TEMP_DIR_FAILED',
          `创建 overrides 临时目录失败: ${overridesRoot}`
        );
      }

      // 仅白名单目录会被复制，因此 logs/crash-reports/mobileglues/
      // last_jvm_output.log 天然不会进入整合包；黑名单再兜底一次。
      const dirsToCopy: string[] = ['mods'];
      if (options.includeConfig === true) {
        dirsToCopy.push('config');
      }
      if (options.includeResourcePacks === true) {
        dirsToCopy.push('resourcepacks');
      }
      if (options.includeShaderPacks === true) {
        dirsToCopy.push('shaderpacks');
      }
      if (options.includeSaves === true) {
        dirsToCopy.push('saves');
      }
      for (const dirName of dirsToCopy) {
        if (ModpackManager.isExcludedExportPath(dirName)) {
          continue;
        }
        const sourceChild: string | undefined =
          PathUtils.tryResolveWithin(sourceDir, dirName);
        if (sourceChild === undefined) {
          return ResultFactory.failure<string>(
            'MODPACK_EXPORT_UNSAFE_PATH',
            `导出源路径不安全: ${dirName}`
          );
        }
        if (!FileSystemHelper.existsSync(sourceChild)) {
          continue;
        }
        if (!ModpackManager.isPlainDirectory(sourceChild)) {
          warnings.push(`导出时跳过非普通目录: ${dirName}`);
          continue;
        }
        const copyDirResult: CoreResult<number> =
          await this.copyDirectoryTree(sourceChild, overridesRoot, dirName, warnings);
        if (!copyDirResult.ok) {
          return ModpackManager.copyFailure<string>(
            copyDirResult,
            'MODPACK_EXPORT_COPY_FAILED',
            `复制导出目录失败: ${dirName}`
          );
        }
      }

      // options.txt 是文件，始终复制（若存在）。
      const optionsSource: string | undefined =
        PathUtils.tryResolveWithin(sourceDir, 'options.txt');
      if (optionsSource === undefined) {
        return ResultFactory.failure<string>(
          'MODPACK_EXPORT_UNSAFE_PATH',
          '导出源 options.txt 路径不安全'
        );
      }
      if (FileSystemHelper.existsSync(optionsSource)) {
        if (ModpackManager.isPlainFile(optionsSource)) {
          const optionsDest: string = PathUtils.join(overridesRoot, 'options.txt');
          const optionsCopy: CoreResult<boolean> =
            await FileSystemHelper.copyFile(optionsSource, optionsDest, true);
          if (!optionsCopy.ok) {
            return ModpackManager.copyFailure<string>(
              optionsCopy,
              'MODPACK_EXPORT_COPY_FAILED',
              '复制 options.txt 失败'
            );
          }
        } else {
          warnings.push('导出时跳过符号链接或非普通文件: options.txt');
        }
      }

      const loaderId: string = ModpackManager.buildLoaderId(instance);
      if (instance.modLoader !== ModLoaderType.VANILLA &&
        instance.modLoader !== ModLoaderType.FABRIC &&
        instance.modLoader !== ModLoaderType.FORGE &&
        instance.modLoader !== ModLoaderType.NEOFORGE) {
        HmclLogger.getInstance().warn(
          LOG_TAG,
          `实例加载器 ${instance.modLoader} 不受整合包格式支持，将按原版写入清单`
        );
      } else if (instance.modLoader !== ModLoaderType.VANILLA &&
        loaderId.endsWith('-')) {
        HmclLogger.getInstance().warn(
          LOG_TAG,
          `实例 ${instance.id} 缺少 modLoaderVersion，导出清单中的加载器版本为空`
        );
      }
      const exportLoaders: RawModLoader[] = [];
      if (loaderId.length > 0) {
        const exportLoader: RawModLoader = { id: loaderId, primary: true };
        exportLoaders.push(exportLoader);
      }
      const minecraftSpec: RawMinecraftSpec = {
        version: instance.minecraftVersion,
        modLoaders: exportLoaders
      };

      if (format === 'hmcl') {
        const mcbbsMeta: McbbsPackMeta = {
          manifestType: 'minecraftModpack',
          manifestVersion: 1,
          name: options.name,
          version: options.version,
          author: options.author,
          description: options.description,
          minecraft: minecraftSpec,
          files: [],
          overrides: DEFAULT_OVERRIDES_DIR
        };
        const cfManifest: CurseForgeManifest = {
          manifestType: 'minecraftModpack',
          manifestVersion: 1,
          name: options.name,
          version: options.version,
          author: options.author,
          description: options.description,
          minecraft: minecraftSpec,
          files: [],
          overrides: DEFAULT_OVERRIDES_DIR
        };
        const writeMeta: CoreResult<boolean> = await FileSystemHelper.writeText(
          PathUtils.join(tempDir, MCBBS_META_NAME),
          JSON.stringify(mcbbsMeta)
        );
        if (!writeMeta.ok) {
          return ModpackManager.copyFailure<string>(
            writeMeta,
            'MODPACK_EXPORT_WRITE_FAILED',
            '写入 mcbbs.packmeta 失败'
          );
        }
        const writeManifest: CoreResult<boolean> = await FileSystemHelper.writeText(
          PathUtils.join(tempDir, CURSEFORGE_MANIFEST_NAME),
          JSON.stringify(cfManifest)
        );
        if (!writeManifest.ok) {
          return ModpackManager.copyFailure<string>(
            writeManifest,
            'MODPACK_EXPORT_WRITE_FAILED',
            '写入 manifest.json 失败'
          );
        }
      } else {
        const loaderVersion: string = instance.modLoaderVersion !== undefined
          ? instance.modLoaderVersion.trim()
          : '';
        const dependencies: Record<string, string> = {};
        dependencies['minecraft'] = instance.minecraftVersion;
        if (loaderVersion.length > 0) {
          if (instance.modLoader === ModLoaderType.FABRIC) {
            dependencies['fabric-loader'] = loaderVersion;
          } else if (instance.modLoader === ModLoaderType.FORGE) {
            dependencies['forge'] = loaderVersion;
          } else if (instance.modLoader === ModLoaderType.NEOFORGE) {
            dependencies['neoforge'] = loaderVersion;
          }
        }
        const versionId: string = options.version.trim().length > 0
          ? options.version
          : '1.0.0';
        const index: ModrinthIndex = {
          formatVersion: 1,
          game: 'minecraft',
          versionId: versionId,
          name: options.name,
          summary: options.description,
          files: [],
          dependencies: dependencies
        };
        const writeIndex: CoreResult<boolean> = await FileSystemHelper.writeText(
          PathUtils.join(tempDir, MRPACK_INDEX_NAME),
          JSON.stringify(index)
        );
        if (!writeIndex.ok) {
          return ModpackManager.copyFailure<string>(
            writeIndex,
            'MODPACK_EXPORT_WRITE_FAILED',
            '写入 modrinth.index.json 失败'
          );
        }
      }

      // 先确认父目录可用，再移除旧文件，避免旧文件在内容准备阶段被误删。
      const outputParent: string = PathUtils.dirname(normalizedOutput);
      if (outputParent.length > 0 && outputParent !== '.' && outputParent !== '/') {
        const parentResult: CoreResult<boolean> =
          await FileSystemHelper.ensureDir(outputParent);
        if (!parentResult.ok) {
          return ModpackManager.copyFailure<string>(
            parentResult,
            'MODPACK_EXPORT_OUTPUT_FAILED',
            `创建导出父目录失败: ${outputParent}`
          );
        }
      }
      if (FileSystemHelper.isDirectorySync(normalizedOutput)) {
        return ResultFactory.failure<string>(
          'MODPACK_EXPORT_OUTPUT_IS_DIRECTORY',
          `导出路径是目录而非文件: ${outputPath}`
        );
      }
      if (FileSystemHelper.existsSync(normalizedOutput)) {
        const removeOldResult: CoreResult<boolean> =
          await FileSystemHelper.removeRecursive(normalizedOutput);
        if (!removeOldResult.ok) {
          return ModpackManager.copyFailure<string>(
            removeOldResult,
            'MODPACK_EXPORT_OUTPUT_FAILED',
            `删除已有导出文件失败: ${normalizedOutput}`
          );
        }
      }

      try {
        await zlib.compressFile(tempDir, normalizedOutput, MODPACK_COMPRESS_OPTIONS);
      } catch (error) {
        await FileSystemHelper.removeRecursive(normalizedOutput);
        HmclLogger.getInstance().error(
          LOG_TAG,
          `压缩整合包失败: ${ModpackManager.describeError(error as Object)}`
        );
        return ResultFactory.failure<string>(
          'MODPACK_EXPORT_COMPRESS_FAILED',
          `压缩整合包失败: ${outputPath}`,
          ModpackManager.describeError(error as Object)
        );
      }
      if (!ModpackManager.isPlainFile(normalizedOutput)) {
        return ResultFactory.failure<string>(
          'MODPACK_EXPORT_OUTPUT_MISSING',
          `压缩完成但未找到导出文件: ${normalizedOutput}`
        );
      }
      if (warnings.length > 0) {
        HmclLogger.getInstance().warn(
          LOG_TAG,
          `导出整合包完成，但有 ${warnings.length} 条提示: ${warnings.join('; ')}`
        );
      }
      HmclLogger.getInstance().info(LOG_TAG, `整合包已导出到 ${normalizedOutput}`);
      return ResultFactory.success<string>(outputPath);
    } finally {
      const cleanupResult: CoreResult<boolean> =
        await FileSystemHelper.removeRecursive(tempDir);
      if (!cleanupResult.ok) {
        HmclLogger.getInstance().warn(
          LOG_TAG,
          `清理导出临时目录失败: ${tempDir} (${ModpackManager.errorText(cleanupResult)})`
        );
      }
    }
  }

  // -------------------------------------------------------------------------
  // Instance ID / loader helpers
  // -------------------------------------------------------------------------

  /**
   * Prefer a sanitized custom name, otherwise use modpack-<pack>-<tail>.
   * Only [A-Za-z0-9._-] is kept; collisions with existing version dirs or
   * the vanilla version directory get a timestamp suffix and/or counter.
   */
  private allocateInstanceId(
    customName: string,
    packName: string,
    minecraftVersion: string
  ): string {
    const versionsDir: string = PathUtils.join(this.minecraftDir, 'versions');
    const timestampTail: string = ModpackManager.timestampTail();
    const customPart: string =
      ModpackManager.sanitizeInstancePart(customName, MAX_CUSTOM_NAME_PART_LENGTH);
    const packPart: string =
      ModpackManager.sanitizeInstancePart(packName, MAX_PACK_NAME_PART_LENGTH);
    const fallbackBase: string = packPart.length > 0 ? 'modpack-' + packPart : 'modpack';
    const base: string = customPart.length > 0 ? customPart : fallbackBase;
    let candidate: string = customPart.length > 0 ? base : `${base}-${timestampTail}`;
    candidate = ModpackManager.finishInstanceId(candidate);
    let attempt: number = 0;
    while (candidate === minecraftVersion ||
      !GameInstallTask.isSafeVersionId(candidate) ||
      FileSystemHelper.existsSync(PathUtils.join(versionsDir, candidate))) {
      attempt += 1;
      if (attempt === 1) {
        candidate = `${base}-${timestampTail}`;
      } else {
        candidate = `${base}-${timestampTail}-${attempt}`;
      }
      candidate = ModpackManager.finishInstanceId(candidate);
    }
    return candidate;
  }

  private static sanitizeInstancePart(raw: string, maxLength: number): string {
    if (typeof raw !== 'string' || raw.trim().length === 0) {
      return '';
    }
    const trimmed: string = raw.trim();
    let result: string = '';
    let lastWasDash: boolean = false;
    for (let i = 0; i < trimmed.length; i++) {
      if (result.length >= maxLength) {
        break;
      }
      const code: number = trimmed.charCodeAt(i);
      const isDigit: boolean = code >= 48 && code <= 57;
      const isUpper: boolean = code >= 65 && code <= 90;
      const isLower: boolean = code >= 97 && code <= 122;
      const isAllowedPunctuation: boolean = code === 45 || code === 46 || code === 95;
      if (isDigit || isUpper || isLower || isAllowedPunctuation) {
        result += trimmed.charAt(i);
        lastWasDash = false;
      } else if (!lastWasDash) {
        result += '-';
        lastWasDash = true;
      }
    }
    while (result.length > 0 &&
      (result.charAt(0) === '-' || result.charAt(0) === '.')) {
      result = result.substring(1);
    }
    while (result.length > 0 &&
      (result.charAt(result.length - 1) === '-' ||
        result.charAt(result.length - 1) === '.')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  private static finishInstanceId(raw: string): string {
    let value: string = raw;
    if (value.length > MAX_INSTANCE_ID_LENGTH) {
      value = value.substring(0, MAX_INSTANCE_ID_LENGTH);
    }
    while (value.length > 0 &&
      (value.charAt(0) === '-' || value.charAt(0) === '.')) {
      value = value.substring(1);
    }
    while (value.length > 0 &&
      (value.charAt(value.length - 1) === '-' ||
        value.charAt(value.length - 1) === '.')) {
      value = value.substring(0, value.length - 1);
    }
    return value.length > 0 ? value : 'modpack';
  }

  private static timestampTail(): string {
    const text: string = Date.now().toString();
    return text.length > 6 ? text.substring(text.length - 6) : text;
  }

  private static buildLoaderId(instance: GameInstance): string {
    let prefix: string = '';
    if (instance.modLoader === ModLoaderType.FABRIC) {
      prefix = 'fabric';
    } else if (instance.modLoader === ModLoaderType.FORGE) {
      prefix = 'forge';
    } else if (instance.modLoader === ModLoaderType.NEOFORGE) {
      prefix = 'neoforge';
    }
    if (prefix.length === 0) {
      return '';
    }
    const loaderVersion: string = instance.modLoaderVersion !== undefined
      ? instance.modLoaderVersion.trim()
      : '';
    return prefix + '-' + loaderVersion;
  }

  private static isSupportedLoader(loaderType: ModLoaderType): boolean {
    return loaderType === ModLoaderType.VANILLA ||
      loaderType === ModLoaderType.FABRIC ||
      loaderType === ModLoaderType.FORGE ||
      loaderType === ModLoaderType.NEOFORGE;
  }

  private static isExcludedExportPath(name: string): boolean {
    return EXPORT_EXCLUDED_TOP_LEVEL.indexOf(name.toLowerCase()) >= 0;
  }

  // -------------------------------------------------------------------------
  // Common static utilities
  // -------------------------------------------------------------------------

  private static isSymbolicLinkPath(path: string): boolean {
    try {
      return fs.lstatSync(path).isSymbolicLink();
    } catch (error) {
      return true;
    }
  }

  private static isPlainDirectory(path: string): boolean {
    try {
      const stat: fs.Stat = fs.lstatSync(path);
      return stat.isDirectory() && !stat.isSymbolicLink();
    } catch (error) {
      return false;
    }
  }

  private static isPlainFile(path: string): boolean {
    try {
      const stat: fs.Stat = fs.lstatSync(path);
      return stat.isFile() && !stat.isSymbolicLink();
    } catch (error) {
      return false;
    }
  }

  private static isCancelled(token: CancellationToken | undefined): boolean {
    return token !== undefined && token.isCancelled();
  }

  private static cancelledImportResult(): CoreResult<ModpackImportReport> {
    return ResultFactory.failure<ModpackImportReport>(
      'MODPACK_CANCELLED',
      '已取消整合包导入'
    );
  }

  private static appendFailedInstallWarnings(
    warnings: string[],
    stageLabel: string,
    failedItems: DownloadTaskItem[]
  ): void {
    if (failedItems === undefined || failedItems === null ||
      !Array.isArray(failedItems) || failedItems.length === 0) {
      return;
    }
    const samples: string[] = [];
    for (let i = 0; i < failedItems.length && samples.length < 3; i++) {
      const item: DownloadTaskItem = failedItems[i];
      if (item === undefined || item === null) {
        continue;
      }
      let sample: string = '';
      if (typeof item.destinationPath === 'string' && item.destinationPath.length > 0) {
        sample = PathUtils.basename(item.destinationPath);
      } else if (typeof item.id === 'string') {
        sample = item.id;
      }
      if (sample.length > 0 && samples.indexOf(sample) < 0) {
        samples.push(sample);
      }
    }
    let message: string = `${stageLabel}有 ${failedItems.length} 个文件失败`;
    if (samples.length > 0) {
      message += `: ${samples.join(', ')}`;
    }
    if (samples.length < failedItems.length) {
      message += ' 等';
    }
    warnings.push(message);
  }

  private static appendDownloadFailureWarnings(
    warnings: string[],
    failedItems: DownloadTaskItem[]
  ): void {
    ModpackManager.appendFailedInstallWarnings(warnings, '远程文件下载', failedItems);
  }

  private static errorText<T>(result: CoreResult<T>): string {
    const error: CoreError | undefined = result.error;
    if (error === undefined) {
      return '未知错误';
    }
    if (error.detail !== undefined && error.detail.length > 0) {
      return `${error.message} (${error.detail})`;
    }
    return error.message;
  }

  private static copyFailure<T>(
    source: FailureCarrier,
    fallbackCode: string,
    fallbackMessage: string
  ): CoreResult<T> {
    if (source.error !== undefined) {
      return ResultFactory.failure<T>(
        source.error.code,
        source.error.message,
        source.error.detail
      );
    }
    return ResultFactory.failure<T>(fallbackCode, fallbackMessage);
  }

  private static describeError(error: Object): string {
    if (error === undefined || error === null) {
      return '未知错误';
    }
    const businessError: BusinessError = error as BusinessError;
    if (typeof businessError.code === 'number' &&
      typeof businessError.message === 'string' && businessError.message.length > 0) {
      return `[${businessError.code}] ${businessError.message}`;
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
