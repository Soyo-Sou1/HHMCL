import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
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
import { GameInstallTask } from '../download/GameInstallTask';
import { DownloadScheduler } from '../download/DownloadScheduler';
import {
  DownloadBatchReport,
  DownloadOptions,
  DownloadTaskItem,
  IDownloadProvider,
  IDownloadScheduler
} from '../download/DownloadModels';
import { ArtifactDownloadInfo } from '../game/GameModels';

const DEFAULT_TIMEOUT_MS: number = 30000;
const DEFAULT_FABRIC_MAVEN_BASE: string = 'https://maven.fabricmc.net/';
const FABRIC_USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; Fabric Installer)';
const FABRIC_INSTALL_OPTIONS: DownloadOptions = {
  maxConcurrency: 4,
  maxRetries: 2,
  timeoutMs: DEFAULT_TIMEOUT_MS,
  verifySha1: true
};

export interface FabricLoaderInfo {
  version: string;
  stable: boolean;
  maven: string;
  build: number;
}

export interface FabricInstallReport {
  versionId: string;
  minecraftVersion: string;
  loaderVersion: string;
  versionDir: string;
  jsonPath: string;
  totalLibraries: number;
  succeededFiles: number;
  skippedFiles: number;
  failedItems: DownloadTaskItem[];
}

interface RawFabricLoader {
  version?: string;
  stable?: boolean;
  maven?: string;
  build?: number;
}

interface RawFabricLoaderEntry {
  loader?: RawFabricLoader;
}

interface RawFabricLibraryDownloads {
  artifact?: ArtifactDownloadInfo;
}

interface RawFabricLibrary {
  name?: string;
  url?: string;
  sha1?: string;
  size?: number;
  downloads?: RawFabricLibraryDownloads;
}

interface RawFabricArguments {
  game?: Array<string | Record<string, Object>>;
  jvm?: Array<string | Record<string, Object>>;
}

interface RawFabricProfile {
  id?: string;
  inheritsFrom?: string;
  type?: string;
  mainClass?: string;
  arguments?: RawFabricArguments;
  libraries?: RawFabricLibrary[];
}

interface FabricHttpResult {
  completed: boolean;
  status: number;
  body: string;
  errorMessage: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Fabric Loader installer backed by the Fabric Meta API.
 *
 * The meta base URL comes from IDownloadProvider.getFabricMetaBaseUrl(), so
 * BMCLAPI's /fabric-meta mirror is used automatically when configured.
 */
export class FabricInstaller {
  private readonly minecraftDir: string;
  private readonly provider: IDownloadProvider;
  private readonly scheduler: IDownloadScheduler;
  private readonly timeoutMs: number;

  public constructor(
    minecraftDir: string,
    provider: IDownloadProvider,
    scheduler?: IDownloadScheduler,
    timeoutMs: number = DEFAULT_TIMEOUT_MS
  ) {
    const trimmedDir: string = minecraftDir.trim();
    this.minecraftDir = trimmedDir.length > 0 ? PathUtils.normalize(trimmedDir) : '.';
    this.provider = provider;
    this.scheduler = scheduler !== undefined ? scheduler : new DownloadScheduler();
    this.timeoutMs = timeoutMs > 0 ? Math.floor(timeoutMs) : DEFAULT_TIMEOUT_MS;
  }

  public getMinecraftDir(): string {
    return this.minecraftDir;
  }

  /**
   * Fetch Fabric Loader builds compatible with mcVersion as strings.
   */
  public async listFabricLoaders(mcVersion: string): Promise<CoreResult<string[]>> {
    const infosResult: CoreResult<FabricLoaderInfo[]> =
      await this.listFabricLoaderInfos(mcVersion);
    if (!infosResult.ok || infosResult.data === undefined) {
      return FabricInstaller.copyFailure<string[]>(
        infosResult,
        'FABRIC_LOADERS_FAILED',
        `获取 Fabric Loader 列表失败: ${mcVersion}`
      );
    }
    const versions: string[] = [];
    for (const info of infosResult.data) {
      if (versions.indexOf(info.version) < 0) {
        versions.push(info.version);
      }
    }
    return ResultFactory.success<string[]>(versions);
  }

  /**
   * Fetch structured Fabric Loader builds compatible with mcVersion.
   */
  public async listFabricLoaderInfos(mcVersion: string): Promise<CoreResult<FabricLoaderInfo[]>> {
    const version: string = mcVersion.trim();
    if (version.length === 0) {
      return ResultFactory.failure<FabricLoaderInfo[]>(
        'FABRIC_INVALID_MC_VERSION',
        'Minecraft 版本不能为空'
      );
    }
    const metaBase: string = this.getMetaBaseUrl();
    if (metaBase.length === 0) {
      return ResultFactory.failure<FabricLoaderInfo[]>(
        'FABRIC_INVALID_META_URL',
        'Fabric Meta 地址为空'
      );
    }
    const url: string = metaBase + '/v2/versions/loader/' + encodeURIComponent(version);
    const httpResult: FabricHttpResult = await this.httpGet(url);
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'FabricInstaller',
        `获取 Fabric Loader 列表网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<FabricLoaderInfo[]>(
        'FABRIC_NETWORK_ERROR',
        `获取 Fabric Loader 列表失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      return ResultFactory.failure<FabricLoaderInfo[]>(
        'FABRIC_LOADERS_HTTP_ERROR',
        `获取 Fabric Loader 列表失败 (HTTP ${httpResult.status})`
      );
    }
    let raw: RawFabricLoaderEntry[];
    try {
      raw = JSON.parse(httpResult.body) as RawFabricLoaderEntry[];
    } catch (error) {
      return ResultFactory.failure<FabricLoaderInfo[]>(
        'FABRIC_INVALID_RESPONSE',
        'Fabric Loader 列表不是有效 JSON',
        FabricInstaller.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null || !Array.isArray(raw)) {
      return ResultFactory.failure<FabricLoaderInfo[]>(
        'FABRIC_INVALID_RESPONSE',
        'Fabric Loader 列表格式无效'
      );
    }
    const infos: FabricLoaderInfo[] = [];
    for (const entry of raw) {
      if (entry === undefined || entry === null ||
        entry.loader === undefined || entry.loader === null) {
        continue;
      }
      const loader: RawFabricLoader = entry.loader;
      const loaderVersion: string = loader.version !== undefined ? loader.version.trim() : '';
      if (loaderVersion.length === 0) {
        continue;
      }
      const info: FabricLoaderInfo = {
        version: loaderVersion,
        stable: loader.stable === true,
        maven: loader.maven !== undefined ? loader.maven : '',
        build: typeof loader.build === 'number' ? loader.build : 0
      };
      infos.push(info);
    }
    return ResultFactory.success<FabricLoaderInfo[]>(infos);
  }

  public getDefaultVersionId(mcVersion: string, loaderVersion: string): string {
    return mcVersion.trim() + '-fabric-' + loaderVersion.trim();
  }

  /**
   * Fetch a Fabric loader profile, write it as a new version instance and
   * download its Maven libraries (with official fallback URLs).
   */
  public async installFabric(
    mcVersion: string,
    loaderVersion: string,
    customVersionId?: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<FabricInstallReport>> {
    const mc: string = mcVersion.trim();
    const loader: string = loaderVersion.trim();
    if (mc.length === 0 || loader.length === 0) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_INVALID_INPUT',
        'Minecraft 版本与 Fabric Loader 版本不能为空'
      );
    }
    let versionId: string = (customVersionId !== undefined && customVersionId.trim().length > 0)
      ? customVersionId.trim()
      : this.getDefaultVersionId(mc, loader);
    if (!GameInstallTask.isSafeVersionId(versionId)) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_INVALID_VERSION_ID',
        `Fabric 版本 ID 非法: ${versionId}`
      );
    }
    const metaBase: string = this.getMetaBaseUrl();
    if (metaBase.length === 0) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_INVALID_META_URL',
        'Fabric Meta 地址为空'
      );
    }
    const profileUrl: string = metaBase + '/v2/versions/loader/' +
      encodeURIComponent(mc) + '/' + encodeURIComponent(loader) + '/profile/json';
    const httpResult: FabricHttpResult = await this.httpGet(profileUrl);
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'FabricInstaller',
        `获取 Fabric Profile 网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_NETWORK_ERROR',
        `获取 Fabric Profile 失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_PROFILE_HTTP_ERROR',
        `获取 Fabric Profile 失败 (HTTP ${httpResult.status})`
      );
    }
    let profile: RawFabricProfile;
    try {
      profile = JSON.parse(httpResult.body) as RawFabricProfile;
    } catch (error) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_INVALID_RESPONSE',
        'Fabric Profile 不是有效 JSON',
        FabricInstaller.describeError(error as Object)
      );
    }
    if (profile === undefined || profile === null) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_INVALID_RESPONSE',
        'Fabric Profile 响应为空'
      );
    }
    const mainClass: string = profile.mainClass !== undefined ? profile.mainClass.trim() : '';
    if (mainClass.length === 0) {
      return ResultFactory.failure<FabricInstallReport>(
        'FABRIC_INVALID_PROFILE',
        'Fabric Profile 缺少 mainClass'
      );
    }
    const inheritsFrom: string = (profile.inheritsFrom !== undefined &&
      profile.inheritsFrom.trim().length > 0)
      ? profile.inheritsFrom.trim()
      : mc;
    if (versionId === inheritsFrom) {
      versionId = this.getDefaultVersionId(mc, loader);
    }
    profile.id = versionId;
    profile.inheritsFrom = inheritsFrom;

    const versionDir: string = PathUtils.join(this.minecraftDir, 'versions', versionId);
    const jsonPath: string = PathUtils.join(versionDir, versionId + '.json');
    const librariesDir: string = PathUtils.join(this.minecraftDir, 'libraries');
    const dirs: string[] = [PathUtils.join(this.minecraftDir, 'versions'), versionDir, librariesDir];
    for (const dir of dirs) {
      const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(dir);
      if (!dirResult.ok) {
        return FabricInstaller.copyFailure<FabricInstallReport>(
          dirResult,
          'FABRIC_MKDIR_FAILED',
          `无法创建 Fabric 安装目录: ${dir}`
        );
      }
    }
    const libraryTasks: DownloadTaskItem[] =
      this.buildLibraryTasks(profile.libraries, librariesDir);
    if (libraryTasks.length === 0) {
      const publishEmpty: CoreResult<boolean> = await this.writeProfileJson(jsonPath, profile);
      if (!publishEmpty.ok) {
        return FabricInstaller.copyFailure<FabricInstallReport>(
          publishEmpty,
          'FABRIC_PROFILE_WRITE_FAILED',
          `写入 Fabric Profile 失败: ${jsonPath}`
        );
      }
      const emptyReport: FabricInstallReport = {
        versionId: versionId,
        minecraftVersion: mc,
        loaderVersion: loader,
        versionDir: versionDir,
        jsonPath: jsonPath,
        totalLibraries: 0,
        succeededFiles: 0,
        skippedFiles: 0,
        failedItems: []
      };
      return ResultFactory.success<FabricInstallReport>(emptyReport);
    }
    const options: DownloadOptions = {
      maxConcurrency: FABRIC_INSTALL_OPTIONS.maxConcurrency,
      maxRetries: FABRIC_INSTALL_OPTIONS.maxRetries,
      timeoutMs: this.timeoutMs,
      verifySha1: FABRIC_INSTALL_OPTIONS.verifySha1
    };
    const batchResult: CoreResult<DownloadBatchReport> =
      await this.scheduler.downloadBatch(
        'fabric-install-' + versionId,
        `安装 Fabric ${loader} (Minecraft ${mc})`,
        libraryTasks,
        options,
        token,
        onProgress
      );
    if (!batchResult.ok || batchResult.data === undefined) {
      return FabricInstaller.copyFailure<FabricInstallReport>(
        batchResult,
        'FABRIC_LIBRARIES_FAILED',
        `下载 Fabric 依赖库失败: ${versionId}`
      );
    }
    if (token !== undefined && token.isCancelled()) {
      return ResultFactory.failure<FabricInstallReport>('FABRIC_CANCELLED', 'Fabric 安装已取消');
    }
    const publishResult: CoreResult<boolean> = await this.writeProfileJson(jsonPath, profile);
    if (!publishResult.ok) {
      return FabricInstaller.copyFailure<FabricInstallReport>(
        publishResult,
        'FABRIC_PROFILE_WRITE_FAILED',
        `写入 Fabric Profile 失败: ${jsonPath}`
      );
    }
    const report: FabricInstallReport = {
      versionId: versionId,
      minecraftVersion: mc,
      loaderVersion: loader,
      versionDir: versionDir,
      jsonPath: jsonPath,
      totalLibraries: libraryTasks.length,
      succeededFiles: batchResult.data.succeededFiles,
      skippedFiles: batchResult.data.skippedFiles,
      failedItems: batchResult.data.failedItems
    };
    if (report.failedItems.length > 0) {
      HmclLogger.getInstance().warn(
        'FabricInstaller',
        `Fabric ${loader} 安装完成但有 ${report.failedItems.length} 个依赖库失败`
      );
    } else {
      HmclLogger.getInstance().info(
        'FabricInstaller',
        `Fabric ${loader} 已安装到 ${versionId}: 成功 ${report.succeededFiles}, 跳过 ${report.skippedFiles}`
      );
    }
    return ResultFactory.success<FabricInstallReport>(report);
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  private async writeProfileJson(
    jsonPath: string,
    profile: RawFabricProfile
  ): Promise<CoreResult<boolean>> {
    const jsonTempPath: string = jsonPath + '.tmp';
    const writeResult: CoreResult<boolean> =
      await FileSystemHelper.writeText(jsonTempPath, JSON.stringify(profile));
    if (!writeResult.ok) {
      await FileSystemHelper.removeRecursive(jsonTempPath);
      return writeResult;
    }
    const moveResult: CoreResult<boolean> =
      await FileSystemHelper.moveFile(jsonTempPath, jsonPath, true);
    if (!moveResult.ok) {
      await FileSystemHelper.removeRecursive(jsonTempPath);
      return moveResult;
    }
    return ResultFactory.success<boolean>(true);
  }

  private getMetaBaseUrl(): string {
    let base: string = this.provider.getFabricMetaBaseUrl().trim();
    while (base.length > 0 && base.charAt(base.length - 1) === '/') {
      base = base.substring(0, base.length - 1);
    }
    return base;
  }

  private buildLibraryTasks(libraries: RawFabricLibrary[] | undefined, librariesDir: string): DownloadTaskItem[] {
    const tasks: DownloadTaskItem[] = [];
    if (libraries === undefined || !Array.isArray(libraries)) {
      return tasks;
    }
    const seenDestinations: string[] = [];
    for (const library of libraries) {
      if (library === undefined || library === null ||
        typeof library.name !== 'string' || library.name.length === 0) {
        continue;
      }
      const relativePath: string | undefined =
        GameInstallTask.deriveLibraryRelativePath(library.name);
      if (relativePath === undefined) {
        continue;
      }
      const destination: string | undefined =
        PathUtils.tryResolveWithin(librariesDir, relativePath);
      if (destination === undefined) {
        continue;
      }
      if (seenDestinations.indexOf(destination) >= 0) {
        continue;
      }
      const artifact: ArtifactDownloadInfo | undefined =
        (library.downloads !== undefined && library.downloads !== null)
          ? library.downloads.artifact
          : undefined;
      let officialUrl: string = '';
      let expectedSha1: string | undefined = undefined;
      let expectedSize: number | undefined = undefined;
      if (artifact !== undefined && artifact !== null) {
        if (artifact.url !== undefined && artifact.url.length > 0) {
          officialUrl = artifact.url;
        }
        if (artifact.sha1 !== undefined && artifact.sha1.length > 0) {
          expectedSha1 = artifact.sha1.toLowerCase();
        }
        if (artifact.size !== undefined && artifact.size >= 0) {
          expectedSize = artifact.size;
        }
      }
      if (officialUrl.length === 0) {
        let baseUrl: string = library.url !== undefined && library.url.length > 0
          ? library.url
          : DEFAULT_FABRIC_MAVEN_BASE;
        if (!baseUrl.endsWith('/')) {
          baseUrl += '/';
        }
        officialUrl = baseUrl + relativePath;
      }
      if (expectedSha1 === undefined && library.sha1 !== undefined && library.sha1.length > 0) {
        expectedSha1 = library.sha1.toLowerCase();
      }
      if (expectedSize === undefined && library.size !== undefined && library.size >= 0) {
        expectedSize = library.size;
      }
      let primaryUrl: string = this.provider.rewriteUrl(officialUrl);
      if (primaryUrl.length === 0) {
        primaryUrl = officialUrl;
      }
      const task: DownloadTaskItem = {
        id: 'fabric-library:' + relativePath,
        url: primaryUrl,
        destinationPath: destination
      };
      if (primaryUrl !== officialUrl) {
        task.fallbackUrls = [officialUrl];
      }
      if (expectedSha1 !== undefined) {
        task.expectedSha1 = expectedSha1;
      }
      if (expectedSize !== undefined) {
        task.expectedSize = expectedSize;
      }
      tasks.push(task);
      seenDestinations.push(destination);
    }
    return tasks;
  }

  private async httpGet(url: string): Promise<FabricHttpResult> {
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'User-Agent': FABRIC_USER_AGENT
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: this.timeoutMs,
        readTimeout: this.timeoutMs,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      };
      const response: http.HttpResponse = await request.request(url, options);
      let body: string = '';
      if (typeof response.result === 'string') {
        body = response.result;
      }
      return {
        completed: true,
        status: response.responseCode,
        body: body,
        errorMessage: ''
      };
    } catch (error) {
      return {
        completed: false,
        status: 0,
        body: '',
        errorMessage: FabricInstaller.describeError(error as Object)
      };
    } finally {
      if (request !== undefined) {
        try {
          request.destroy();
        } catch (error) {
          // Request already destroyed.
        }
      }
    }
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
    const be: BusinessError = error as BusinessError;
    if (typeof be.code === 'number' && typeof be.message === 'string' && be.message.length > 0) {
      return `[${be.code}] ${be.message}`;
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
