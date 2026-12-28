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
  ArtifactDownloadInfo,
  LibraryEntry,
  LibraryRule,
  LibraryRuleOs,
  MinecraftVersionJson
} from '../game/GameModels';
import {
  DownloadBatchReport,
  DownloadOptions,
  DownloadTaskItem,
  IDownloadProvider,
  IDownloadScheduler,
  VersionSummary
} from './DownloadModels';
import { DownloadScheduler } from './DownloadScheduler';

const DEFAULT_INSTALL_OPTIONS: DownloadOptions = {
  maxConcurrency: 4,
  maxRetries: 2,
  timeoutMs: 30000,
  verifySha1: true
};
const OFFICIAL_ASSETS_BASE: string = 'https://resources.download.minecraft.net';

export interface AssetIndexObjectEntry {
  hash?: string;
  size?: number;
}

export interface AssetIndexDocument {
  objects?: Record<string, AssetIndexObjectEntry>;
  virtual?: boolean;
  map_to_resources?: boolean;
}

export interface GameInstallReport {
  versionId: string;
  minecraftDir: string;
  versionDir: string;
  jsonPath: string;
  clientJarPath: string;
  assetIndexPath: string;
  warnings: string[];
  totalFiles: number;
  succeededFiles: number;
  skippedFiles: number;
  failedItems: DownloadTaskItem[];
}

interface BaseTaskBundle {
  tasks: DownloadTaskItem[];
  warnings: string[];
  clientJarPath: string;
  assetIndexId: string;
  assetIndexPath: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Builds and executes the vanilla Minecraft installation download plan:
 * version JSON -> client JAR + rule-filtered libraries + asset index ->
 * asset objects. Library rules are evaluated for a Linux/ARM64 (OHOS)
 * environment; Windows/macOS native-only entries are skipped.
 */
export class GameInstallTask {
  private readonly minecraftDir: string;
  private readonly provider: IDownloadProvider;
  private readonly scheduler: IDownloadScheduler;

  public constructor(
    minecraftDir: string,
    provider: IDownloadProvider,
    scheduler?: IDownloadScheduler
  ) {
    this.minecraftDir = PathUtils.normalize(minecraftDir.trim());
    this.provider = provider;
    this.scheduler = scheduler !== undefined ? scheduler : new DownloadScheduler();
  }

  public getMinecraftDir(): string {
    return this.minecraftDir;
  }

  public getVersionDir(versionId: string): string {
    return PathUtils.join(this.minecraftDir, 'versions', versionId);
  }

  public getVersionJsonPath(versionId: string): string {
    return PathUtils.join(this.getVersionDir(versionId), versionId + '.json');
  }

  public getClientJarPath(versionId: string): string {
    return PathUtils.join(this.getVersionDir(versionId), versionId + '.jar');
  }

  public getLibrariesDir(): string {
    return PathUtils.join(this.minecraftDir, 'libraries');
  }

  public getAssetsDir(): string {
    return PathUtils.join(this.minecraftDir, 'assets');
  }

  /**
   * Download version metadata, client JAR, libraries, asset index and asset
   * objects. Metadata files are fetched first through DownloadScheduler so
   * network failures, retries and fallback URLs behave consistently.
   */
  public async installVersion(
    version: VersionSummary,
    options?: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<GameInstallReport>> {
    const versionId: string = version.id.trim();
    if (!GameInstallTask.isSafeVersionId(versionId)) {
      return ResultFactory.failure<GameInstallReport>(
        'INSTALL_INVALID_VERSION_ID',
        `版本 ID 非法: ${version.id}`
      );
    }
    if (version.url.trim().length === 0) {
      return ResultFactory.failure<GameInstallReport>(
        'INSTALL_INVALID_VERSION_URL',
        `版本 ${versionId} 缺少 JSON 下载地址`
      );
    }
    const safeOptions: DownloadOptions = options !== undefined ? options : DEFAULT_INSTALL_OPTIONS;
    const versionDir: string = this.getVersionDir(versionId);
    const jsonPath: string = this.getVersionJsonPath(versionId);
    const clientJarPath: string = this.getClientJarPath(versionId);
    const librariesDir: string = this.getLibrariesDir();
    const assetsDir: string = this.getAssetsDir();
    const warnings: string[] = [];

    const dirs: string[] = [
      PathUtils.join(this.minecraftDir, 'versions'),
      versionDir,
      librariesDir,
      assetsDir,
      PathUtils.join(assetsDir, 'indexes'),
      PathUtils.join(assetsDir, 'objects')
    ];
    for (const dir of dirs) {
      const ensureResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(dir);
      if (!ensureResult.ok) {
        return GameInstallTask.copyFailure<GameInstallReport>(
          ensureResult,
          'INSTALL_MKDIR_FAILED',
          `无法创建安装目录: ${dir}`
        );
      }
    }

    // 1. Version JSON.
    const versionJsonTask: DownloadTaskItem | undefined = this.createTask(
      'version-json:' + versionId,
      version.url,
      jsonPath,
      version.sha1,
      undefined
    );
    if (versionJsonTask === undefined) {
      return ResultFactory.failure<GameInstallReport>(
        'INSTALL_INVALID_VERSION_URL',
        `版本 ${versionId} 的 JSON 下载地址无效`
      );
    }
    const jsonDownload: CoreResult<string> =
      await this.scheduler.downloadFile(versionJsonTask, safeOptions, token, undefined);
    if (!jsonDownload.ok) {
      return GameInstallTask.copyFailure<GameInstallReport>(
        jsonDownload,
        'INSTALL_VERSION_JSON_FAILED',
        `下载版本 JSON 失败: ${versionId}`
      );
    }
    const jsonTextResult: CoreResult<string> = await FileSystemHelper.readText(jsonPath);
    if (!jsonTextResult.ok || jsonTextResult.data === undefined) {
      return GameInstallTask.copyFailure<GameInstallReport>(
        jsonTextResult,
        'INSTALL_VERSION_JSON_READ_FAILED',
        `读取版本 JSON 失败: ${jsonPath}`
      );
    }
    let versionJson: MinecraftVersionJson;
    try {
      versionJson = JSON.parse(jsonTextResult.data) as MinecraftVersionJson;
    } catch (error) {
      return ResultFactory.failure<GameInstallReport>(
        'INSTALL_VERSION_JSON_PARSE_FAILED',
        `版本 JSON 解析失败: ${versionId}`,
        GameInstallTask.describeError(error as Object)
      );
    }
    if (versionJson === undefined || versionJson === null) {
      return ResultFactory.failure<GameInstallReport>(
        'INSTALL_VERSION_JSON_PARSE_FAILED',
        `版本 JSON 为空: ${versionId}`
      );
    }

    // 2. Client JAR, libraries and asset index.
    const baseBundle: BaseTaskBundle =
      this.buildBaseTaskBundle(versionId, versionJson, warnings);
    let succeededFiles: number = 0;
    let skippedFiles: number = 0;
    const failedItems: DownloadTaskItem[] = [];
    if (baseBundle.tasks.length > 0) {
      const baseResult: CoreResult<DownloadBatchReport> = await this.scheduler.downloadBatch(
        'game-install-' + versionId + '-base',
        `安装 Minecraft ${versionId}（基础文件）`,
        baseBundle.tasks,
        safeOptions,
        token,
        onProgress
      );
      if (!baseResult.ok || baseResult.data === undefined) {
        return GameInstallTask.copyFailure<GameInstallReport>(
          baseResult,
          'INSTALL_BASE_DOWNLOAD_FAILED',
          `下载基础文件失败: ${versionId}`
        );
      }
      succeededFiles += baseResult.data.succeededFiles;
      skippedFiles += baseResult.data.skippedFiles;
      for (const failed of baseResult.data.failedItems) {
        failedItems.push(failed);
      }
    }

    // 3. Asset index JSON.
    let assetTasks: DownloadTaskItem[] = [];
    if (baseBundle.assetIndexId.length > 0 && baseBundle.assetIndexPath.length > 0) {
      const assetIndexTaskId: string = 'asset-index:' + baseBundle.assetIndexId;
      let assetIndexFailed: boolean = false;
      for (const failed of failedItems) {
        if (failed.id === assetIndexTaskId) {
          assetIndexFailed = true;
          break;
        }
      }
      if (assetIndexFailed) {
        return ResultFactory.failure<GameInstallReport>(
          'INSTALL_ASSET_INDEX_FAILED',
          `资源索引下载失败: ${baseBundle.assetIndexId}`,
          'resource index is listed in failedItems'
        );
      }
      const indexTextResult: CoreResult<string> =
        await FileSystemHelper.readText(baseBundle.assetIndexPath);
      if (!indexTextResult.ok || indexTextResult.data === undefined) {
        return GameInstallTask.copyFailure<GameInstallReport>(
          indexTextResult,
          'INSTALL_ASSET_INDEX_READ_FAILED',
          `读取资源索引失败: ${baseBundle.assetIndexPath}`
        );
      }
      let assetIndexDoc: AssetIndexDocument;
      try {
        assetIndexDoc = JSON.parse(indexTextResult.data) as AssetIndexDocument;
      } catch (error) {
        return ResultFactory.failure<GameInstallReport>(
          'INSTALL_ASSET_INDEX_PARSE_FAILED',
          `资源索引 JSON 解析失败: ${baseBundle.assetIndexId}`,
          GameInstallTask.describeError(error as Object)
        );
      }
      if (assetIndexDoc !== undefined && assetIndexDoc !== null) {
        assetTasks = this.buildAssetTasks(assetIndexDoc, warnings);
      }
    }

    // 4. Asset object files.
    if (assetTasks.length > 0) {
      const assetResult: CoreResult<DownloadBatchReport> = await this.scheduler.downloadBatch(
        'game-install-' + versionId + '-assets',
        `安装 Minecraft ${versionId}（资源文件）`,
        assetTasks,
        safeOptions,
        token,
        onProgress
      );
      if (!assetResult.ok || assetResult.data === undefined) {
        return GameInstallTask.copyFailure<GameInstallReport>(
          assetResult,
          'INSTALL_ASSETS_DOWNLOAD_FAILED',
          `下载资源文件失败: ${versionId}`
        );
      }
      succeededFiles += assetResult.data.succeededFiles;
      skippedFiles += assetResult.data.skippedFiles;
      for (const failed of assetResult.data.failedItems) {
        failedItems.push(failed);
      }
    }

    const report: GameInstallReport = {
      versionId: versionId,
      minecraftDir: this.minecraftDir,
      versionDir: versionDir,
      jsonPath: jsonPath,
      clientJarPath: baseBundle.clientJarPath.length > 0
        ? baseBundle.clientJarPath
        : clientJarPath,
      assetIndexPath: baseBundle.assetIndexPath,
      warnings: baseBundle.warnings,
      totalFiles: succeededFiles + skippedFiles + failedItems.length,
      succeededFiles: succeededFiles,
      skippedFiles: skippedFiles,
      failedItems: failedItems
    };
    if (failedItems.length > 0) {
      HmclLogger.getInstance().warn(
        'GameInstallTask',
        `Minecraft ${versionId} 安装完成但有 ${failedItems.length} 个文件失败`
      );
    } else {
      HmclLogger.getInstance().info(
        'GameInstallTask',
        `Minecraft ${versionId} 安装完成: 成功 ${succeededFiles}, 跳过 ${skippedFiles}`
      );
    }
    return ResultFactory.success<GameInstallReport>(report);
  }

  /**
   * Alias for installVersion().
   */
  public async install(
    version: VersionSummary,
    options?: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<GameInstallReport>> {
    return await this.installVersion(version, options, token, onProgress);
  }

  /**
   * Build client + allowed library + asset index download tasks from a
   * version JSON document.
   */
  public buildBaseDownloadTasks(versionId: string, versionJson: MinecraftVersionJson): DownloadTaskItem[] {
    const bundle: BaseTaskBundle = this.buildBaseTaskBundle(versionId, versionJson, []);
    return bundle.tasks;
  }

  /**
   * Expand an asset index document into deduplicated object download tasks.
   */
  public buildAssetDownloadTasks(assetIndex: AssetIndexDocument): DownloadTaskItem[] {
    return this.buildAssetTasks(assetIndex, []);
  }

  /**
   * Rules evaluator for the target environment: Linux/OHOS, ARM64.
   * No rules => allowed. With rules, the first matching rule decides; if no
   * rule matches the library/argument is denied. Unsupported OS versions are
   * treated as non-matching.
   */
  public static evaluateLibraryRules(rules?: LibraryRule[]): boolean {
    if (rules === undefined || rules.length === 0) {
      return true;
    }
    for (const rule of rules) {
      if (rule === undefined || rule === null) {
        continue;
      }
      if (GameInstallTask.ruleOsMatches(rule.os)) {
        return rule.action === 'allow';
      }
    }
    return false;
  }

  public static ruleOsMatches(os?: LibraryRuleOs): boolean {
    if (os === undefined || os === null) {
      return true;
    }
    if (os.name !== undefined && os.name.length > 0) {
      const name: string = os.name.toLowerCase();
      if (name !== 'linux' && name !== 'ohos' && name !== 'harmonyos') {
        return false;
      }
    }
    if (os.arch !== undefined && os.arch.length > 0) {
      const arch: string = os.arch.toLowerCase();
      if (arch !== 'arm64' && arch !== 'aarch64' && arch !== 'arm64-v8a') {
        return false;
      }
    }
    if (os.version !== undefined && os.version.length > 0) {
      // The OHOS/Linux kernel version is not exposed to rule evaluation;
      // version-constrained rules are conservatively treated as non-matching.
      return false;
    }
    return true;
  }

  public static isLibraryAllowed(library: LibraryEntry): boolean {
    if (GameInstallTask.evaluateLibraryRules(library.rules) === false) {
      return false;
    }
    if (GameInstallTask.isWindowsOrMacNativeClassifier(library.name)) {
      return false;
    }
    return true;
  }

  /**
   * Derive the Maven repository relative path from group:artifact:version[:classifier].
   */
  public static deriveLibraryRelativePath(name: string): string | undefined {
    const parts: string[] = name.split(':');
    if (parts.length < 3) {
      return undefined;
    }
    const group: string = parts[0].trim();
    const artifact: string = parts[1].trim();
    const version: string = parts[2].trim();
    const classifier: string = parts.length >= 4 ? parts[3].trim() : '';
    if (group.length === 0 || artifact.length === 0 || version.length === 0) {
      return undefined;
    }
    const groupPath: string = group.split('.').join('/');
    let fileName: string = artifact + '-' + version;
    if (classifier.length > 0) {
      fileName += '-' + classifier;
    }
    fileName += '.jar';
    return groupPath + '/' + artifact + '/' + version + '/' + fileName;
  }

  public static isSafeVersionId(versionId: string): boolean {
    if (versionId.length === 0 || versionId === '.' || versionId === '..') {
      return false;
    }
    if (versionId.indexOf('/') >= 0 || versionId.indexOf('\\') >= 0 ||
      versionId.indexOf('\0') >= 0) {
      return false;
    }
    return versionId.trim() === versionId;
  }

  // ---------------------------------------------------------------------------
  // Internal builders
  // ---------------------------------------------------------------------------

  private buildBaseTaskBundle(
    versionId: string,
    versionJson: MinecraftVersionJson,
    warnings: string[]
  ): BaseTaskBundle {
    const versionDir: string = this.getVersionDir(versionId);
    const librariesDir: string = this.getLibrariesDir();
    const assetsDir: string = this.getAssetsDir();
    const clientJarPath: string = this.getClientJarPath(versionId);
    const tasks: DownloadTaskItem[] = [];

    // Client JAR.
    if (versionJson.downloads !== undefined && versionJson.downloads !== null &&
      versionJson.downloads.client !== undefined && versionJson.downloads.client !== null) {
      const client: ArtifactDownloadInfo = versionJson.downloads.client;
      const clientUrl: string = client.url !== undefined ? client.url : '';
      if (clientUrl.length > 0) {
        const clientTask: DownloadTaskItem | undefined = this.createTask(
          'client:' + versionId,
          clientUrl,
          clientJarPath,
          client.sha1,
          client.size
        );
        if (clientTask !== undefined) {
          tasks.push(clientTask);
        }
      } else {
        warnings.push('版本 JSON 的 downloads.client 缺少 url，跳过客户端 JAR 下载');
      }
    } else {
      warnings.push('版本 JSON 缺少 downloads.client，跳过客户端 JAR 下载');
    }

    // Libraries.
    const libraryEntries: LibraryEntry[] =
      (versionJson.libraries !== undefined && Array.isArray(versionJson.libraries))
        ? versionJson.libraries
        : [];
    const seenLibraryDestinations: string[] = [];
    for (const library of libraryEntries) {
      if (library === undefined || library === null) {
        continue;
      }
      if (typeof library.name !== 'string' || library.name.length === 0) {
        continue;
      }
      if (!GameInstallTask.isLibraryAllowed(library)) {
        continue;
      }
      const artifact: ArtifactDownloadInfo | undefined =
        (library.downloads !== undefined && library.downloads !== null)
          ? library.downloads.artifact
          : undefined;
      const relativePath: string =
        GameInstallTask.resolveLibraryRelativePath(library.name, artifact, librariesDir);
      if (relativePath.length === 0) {
        warnings.push(`无法解析依赖库路径: ${library.name}`);
        continue;
      }
      const destination: string = PathUtils.join(librariesDir, relativePath);
      if (seenLibraryDestinations.indexOf(destination) >= 0) {
        continue;
      }
      let downloadUrl: string = '';
      let expectedSha1: string | undefined = undefined;
      let expectedSize: number | undefined = undefined;
      if (artifact !== undefined && artifact !== null) {
        if (artifact.url !== undefined && artifact.url.length > 0) {
          downloadUrl = artifact.url;
        }
        if (artifact.sha1 !== undefined && artifact.sha1.length > 0) {
          expectedSha1 = artifact.sha1.toLowerCase();
        }
        if (artifact.size !== undefined && artifact.size >= 0) {
          expectedSize = artifact.size;
        }
      }
      if (downloadUrl.length === 0 && library.url !== undefined && library.url.length > 0) {
        let baseUrl: string = library.url;
        if (!baseUrl.endsWith('/')) {
          baseUrl = baseUrl + '/';
        }
        downloadUrl = baseUrl + relativePath;
      }
      if (downloadUrl.length === 0) {
        warnings.push(`依赖库缺少下载地址: ${library.name}`);
        continue;
      }
      const libraryTask: DownloadTaskItem | undefined = this.createTask(
        'library:' + relativePath,
        downloadUrl,
        destination,
        expectedSha1,
        expectedSize
      );
      if (libraryTask !== undefined) {
        tasks.push(libraryTask);
        seenLibraryDestinations.push(destination);
      }
    }

    // Asset index JSON.
    let assetIndexId: string = '';
    let assetIndexPath: string = '';
    if (versionJson.assetIndex !== undefined && versionJson.assetIndex !== null) {
      const rawIndexId: string = versionJson.assetIndex.id !== undefined
        ? versionJson.assetIndex.id
        : '';
      const safeIndexId: string = PathUtils.basename(rawIndexId.trim());
      if (safeIndexId.length > 0 &&
        versionJson.assetIndex.url !== undefined &&
        versionJson.assetIndex.url.length > 0) {
        assetIndexId = safeIndexId;
        assetIndexPath = PathUtils.join(assetsDir, 'indexes', safeIndexId + '.json');
        const indexTask: DownloadTaskItem | undefined = this.createTask(
          'asset-index:' + safeIndexId,
          versionJson.assetIndex.url,
          assetIndexPath,
          versionJson.assetIndex.sha1,
          versionJson.assetIndex.size
        );
        if (indexTask !== undefined) {
          tasks.push(indexTask);
        }
      } else {
        warnings.push('版本 JSON 的 assetIndex 信息不完整，跳过资源索引下载');
      }
    } else {
      warnings.push('版本 JSON 缺少 assetIndex 信息，跳过资源索引下载');
    }

    const bundle: BaseTaskBundle = {
      tasks: tasks,
      warnings: warnings,
      clientJarPath: clientJarPath,
      assetIndexId: assetIndexId,
      assetIndexPath: assetIndexPath
    };
    return bundle;
  }

  private buildAssetTasks(assetIndex: AssetIndexDocument, warnings: string[]): DownloadTaskItem[] {
    const tasks: DownloadTaskItem[] = [];
    const objects: Record<string, AssetIndexObjectEntry> | undefined = assetIndex.objects;
    if (objects === undefined || objects === null) {
      return tasks;
    }
    const assetsDir: string = this.getAssetsDir();
    const objectRoot: string = PathUtils.join(assetsDir, 'objects');
    const keys: string[] = Object.keys(objects);
    keys.sort();
    const seenHashes: Set<string> = new Set<string>();
    for (const objectName of keys) {
      const entry: AssetIndexObjectEntry = objects[objectName];
      if (entry === undefined || entry === null) {
        continue;
      }
      if (typeof entry.hash !== 'string') {
        continue;
      }
      const hash: string = entry.hash.trim().toLowerCase();
      if (hash.length < 2) {
        warnings.push(`资源索引中 ${objectName} 的哈希无效，已跳过`);
        continue;
      }
      if (seenHashes.has(hash)) {
        continue;
      }
      seenHashes.add(hash);
      const prefix: string = hash.substring(0, 2);
      const destination: string = PathUtils.join(objectRoot, prefix, hash);
      const officialUrl: string = `${OFFICIAL_ASSETS_BASE}/${prefix}/${hash}`;
      let primaryUrl: string = '';
      try {
        primaryUrl = this.provider.getAssetObjectUrl(hash);
      } catch (error) {
        primaryUrl = this.provider.rewriteUrl(officialUrl);
      }
      if (primaryUrl.length === 0) {
        primaryUrl = officialUrl;
      }
      const task: DownloadTaskItem = {
        id: 'asset-object:' + hash,
        url: primaryUrl,
        destinationPath: destination,
        expectedSha1: hash
      };
      if (primaryUrl !== officialUrl) {
        task.fallbackUrls = [officialUrl];
      }
      if (entry.size !== undefined && entry.size >= 0) {
        task.expectedSize = entry.size;
      }
      tasks.push(task);
    }
    return tasks;
  }

  private createTask(
    id: string,
    officialUrl: string,
    destinationPath: string,
    sha1?: string,
    size?: number
  ): DownloadTaskItem | undefined {
    const original: string = officialUrl.trim();
    if (original.length === 0) {
      return undefined;
    }
    let primaryUrl: string = this.provider.rewriteUrl(original);
    if (primaryUrl.length === 0) {
      primaryUrl = original;
    }
    const task: DownloadTaskItem = {
      id: id,
      url: primaryUrl,
      destinationPath: destinationPath
    };
    if (primaryUrl !== original) {
      task.fallbackUrls = [original];
    }
    if (sha1 !== undefined && sha1.trim().length > 0) {
      task.expectedSha1 = sha1.trim().toLowerCase();
    }
    if (size !== undefined && size >= 0) {
      task.expectedSize = size;
    }
    return task;
  }

  private static resolveLibraryRelativePath(
    libraryName: string,
    artifact: ArtifactDownloadInfo | undefined,
    librariesDir: string
  ): string {
    if (artifact !== undefined && artifact !== null &&
      artifact.path !== undefined && artifact.path.trim().length > 0) {
      const resolved: string | undefined =
        PathUtils.tryResolveWithin(librariesDir, artifact.path.trim());
      if (resolved === undefined) {
        return '';
      }
      // Return the path relative to librariesDir.
      const prefix: string = PathUtils.normalize(librariesDir) + '/';
      if (resolved.startsWith(prefix)) {
        return resolved.substring(prefix.length);
      }
      return '';
    }
    const derived: string | undefined = GameInstallTask.deriveLibraryRelativePath(libraryName);
    if (derived === undefined) {
      return '';
    }
    const resolvedDerived: string | undefined =
      PathUtils.tryResolveWithin(librariesDir, derived);
    if (resolvedDerived === undefined) {
      return '';
    }
    return derived;
  }

  private static isWindowsOrMacNativeClassifier(libraryName: string): boolean {
    const lower: string = libraryName.toLowerCase();
    const parts: string[] = lower.split(':');
    if (parts.length >= 4) {
      const classifier: string = parts[3];
      if (classifier.startsWith('natives-windows') ||
        classifier === 'natives-osx' ||
        classifier.startsWith('natives-osx') ||
        classifier === 'natives-macos' ||
        classifier.startsWith('natives-macos')) {
        return true;
      }
    }
    if (lower.indexOf(':natives-windows') >= 0 ||
      lower.indexOf(':natives-osx') >= 0 ||
      lower.indexOf(':natives-macos') >= 0) {
      return true;
    }
    return false;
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

  private static describeError(error: Object): string {
    if (error === undefined || error === null) {
      return '未知错误';
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
