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
import { DownloadScheduler } from '../download/DownloadScheduler';
import {
  DownloadOptions,
  DownloadTaskItem,
  IDownloadScheduler
} from '../download/DownloadModels';
import {
  ILocalModManager,
  IRemoteModRepository,
  LocalModInfo,
  ModLoaderType,
  ModSearchQuery,
  RemoteModFile,
  RemoteModSummary,
  RemoteModVersion
} from './ModModels';
import { LocalModManager } from './LocalModManager';
import { ZipMetadataReader } from './ZipMetadataReader';

export const MODRINTH_API_BASE: string = 'https://api.modrinth.com/v2';
export const MODRINTH_USER_AGENT: string =
  'HHMCL/1.0.0 (HarmonyOS; Hello!Harmony Minecraft Launcher; Modrinth API)';

const DEFAULT_TIMEOUT_MS: number = 30000;
const SHA1_HEX_LENGTH: number = 40;

interface ModrinthHttpResult {
  completed: boolean;
  status: number;
  body: string;
  errorMessage: string;
}

interface RawModrinthSearchHit {
  project_id?: string;
  slug?: string;
  title?: string;
  description?: string;
  author?: string;
  downloads?: number;
  icon_url?: string;
  categories?: string[];
  versions?: string[];
}

interface RawModrinthSearchResponse {
  hits?: RawModrinthSearchHit[];
}

interface RawModrinthHashes {
  sha1?: string;
  sha512?: string;
}

interface RawModrinthFile {
  url?: string;
  filename?: string;
  primary?: boolean;
  size?: number;
  hashes?: RawModrinthHashes;
}

interface RawModrinthVersion {
  id?: string;
  project_id?: string;
  name?: string;
  version_number?: string;
  game_versions?: string[];
  loaders?: string[];
  date_published?: string;
  files?: RawModrinthFile[];
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Modrinth v2 API repository implementation.
 *
 * Search and version listing use GET with a descriptive User-Agent header.
 * downloadModVersion() resolves the primary file, downloads it into modsDir
 * through IDownloadScheduler and returns the LocalModManager-parsed metadata.
 */
export class ModrinthRepository implements IRemoteModRepository {
  private readonly scheduler: IDownloadScheduler;
  private readonly modManager: ILocalModManager;
  private readonly timeoutMs: number;

  public constructor(
    scheduler?: IDownloadScheduler,
    modManager?: ILocalModManager,
    timeoutMs: number = DEFAULT_TIMEOUT_MS
  ) {
    this.scheduler = scheduler !== undefined ? scheduler : new DownloadScheduler();
    this.modManager = modManager !== undefined ? modManager : new LocalModManager();
    this.timeoutMs = timeoutMs > 0 ? Math.floor(timeoutMs) : DEFAULT_TIMEOUT_MS;
  }

  public async searchMods(query: ModSearchQuery): Promise<CoreResult<RemoteModSummary[]>> {
    const facets: string[][] = [];
    facets.push(['project_type:mod']);
    const gameVersion: string = query.gameVersion !== undefined ? query.gameVersion.trim() : '';
    if (gameVersion.length > 0) {
      facets.push(['versions:' + gameVersion]);
    }
    const loaderCategory: string = ModrinthRepository.loaderFacet(query.loader);
    if (loaderCategory.length > 0) {
      facets.push(['categories:' + loaderCategory]);
    }
    let limit: number = Math.floor(query.limit);
    if (!(limit >= 1)) {
      limit = 20;
    }
    if (limit > 100) {
      limit = 100;
    }
    let offset: number = Math.floor(query.offset);
    if (!(offset >= 0)) {
      offset = 0;
    }
    const sortIndex: string = ModrinthRepository.mapSortBy(query.sortBy);
    const params: string[] = [];
    params.push('query=' + encodeURIComponent(query.keyword.trim()));
    params.push('facets=' + encodeURIComponent(JSON.stringify(facets)));
    params.push('limit=' + limit.toString());
    params.push('offset=' + offset.toString());
    params.push('index=' + encodeURIComponent(sortIndex));
    const url: string = MODRINTH_API_BASE + '/search?' + params.join('&');
    const httpResult: ModrinthHttpResult = await this.httpGet(url);
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'ModrinthRepository',
        `搜索 Modrinth 网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<RemoteModSummary[]>(
        'MODRINTH_NETWORK_ERROR',
        `搜索 Modrinth 失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      return ResultFactory.failure<RemoteModSummary[]>(
        'MODRINTH_HTTP_ERROR',
        `搜索 Modrinth 失败 (HTTP ${httpResult.status})`
      );
    }
    let raw: RawModrinthSearchResponse;
    try {
      raw = JSON.parse(httpResult.body) as RawModrinthSearchResponse;
    } catch (error) {
      return ResultFactory.failure<RemoteModSummary[]>(
        'MODRINTH_INVALID_RESPONSE',
        'Modrinth 搜索响应不是有效 JSON',
        ModrinthRepository.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null) {
      return ResultFactory.failure<RemoteModSummary[]>(
        'MODRINTH_INVALID_RESPONSE',
        'Modrinth 搜索响应为空'
      );
    }
    if (raw.hits === undefined) {
      return ResultFactory.success<RemoteModSummary[]>([]);
    }
    if (!Array.isArray(raw.hits)) {
      return ResultFactory.failure<RemoteModSummary[]>(
        'MODRINTH_INVALID_RESPONSE',
        'Modrinth 搜索响应格式无效'
      );
    }
    const summaries: RemoteModSummary[] = [];
    for (const hit of raw.hits) {
      if (hit === undefined || hit === null) {
        continue;
      }
      const projectId: string = hit.project_id !== undefined ? hit.project_id : '';
      if (projectId.length === 0) {
        continue;
      }
      const slug: string = hit.slug !== undefined && hit.slug.length > 0
        ? hit.slug
        : projectId;
      const categories: string[] = [];
      const supportedLoaders: string[] = [];
      if (hit.categories !== undefined && Array.isArray(hit.categories)) {
        for (const category of hit.categories) {
          if (typeof category !== 'string') {
            continue;
          }
          categories.push(category);
          if (ModrinthRepository.isLoaderCategory(category)) {
            supportedLoaders.push(category.toLowerCase());
          }
        }
      }
      const gameVersions: string[] = [];
      if (hit.versions !== undefined && Array.isArray(hit.versions)) {
        for (const version of hit.versions) {
          if (typeof version === 'string') {
            gameVersions.push(version);
          }
        }
      }
      const summary: RemoteModSummary = {
        projectId: projectId,
        slug: slug,
        title: hit.title !== undefined && hit.title.length > 0 ? hit.title : slug,
        description: hit.description !== undefined ? hit.description : '',
        author: hit.author !== undefined ? hit.author : '',
        downloads: typeof hit.downloads === 'number' && hit.downloads >= 0 ? hit.downloads : 0,
        categories: categories,
        supportedLoaders: supportedLoaders,
        gameVersions: gameVersions
      };
      if (hit.icon_url !== undefined && hit.icon_url.length > 0) {
        summary.iconUrl = hit.icon_url;
      }
      summaries.push(summary);
    }
    return ResultFactory.success<RemoteModSummary[]>(summaries);
  }

  public async listModVersions(
    projectId: string,
    gameVersion?: string,
    loader?: ModLoaderType
  ): Promise<CoreResult<RemoteModVersion[]>> {
    const trimmedId: string = projectId.trim();
    if (trimmedId.length === 0) {
      return ResultFactory.failure<RemoteModVersion[]>(
        'MODRINTH_INVALID_PROJECT',
        'Modrinth 项目 ID 不能为空'
      );
    }
    const params: string[] = [];
    if (gameVersion !== undefined && gameVersion.trim().length > 0) {
      const gameArray: string[] = [gameVersion.trim()];
      params.push('game_versions=' + encodeURIComponent(JSON.stringify(gameArray)));
    }
    if (loader !== undefined && loader !== ModLoaderType.VANILLA &&
      loader !== ModLoaderType.UNKNOWN) {
      const loaderArray: string[] = [loader];
      params.push('loaders=' + encodeURIComponent(JSON.stringify(loaderArray)));
    }
    let url: string = MODRINTH_API_BASE + '/project/' +
      encodeURIComponent(trimmedId) + '/version';
    if (params.length > 0) {
      url += '?' + params.join('&');
    }
    const httpResult: ModrinthHttpResult = await this.httpGet(url);
    if (!httpResult.completed) {
      return ResultFactory.failure<RemoteModVersion[]>(
        'MODRINTH_NETWORK_ERROR',
        `获取 Modrinth 版本列表失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      return ResultFactory.failure<RemoteModVersion[]>(
        'MODRINTH_HTTP_ERROR',
        `获取 Modrinth 版本列表失败 (HTTP ${httpResult.status})`
      );
    }
    let raw: RawModrinthVersion[];
    try {
      raw = JSON.parse(httpResult.body) as RawModrinthVersion[];
    } catch (error) {
      return ResultFactory.failure<RemoteModVersion[]>(
        'MODRINTH_INVALID_RESPONSE',
        'Modrinth 版本列表响应不是有效 JSON',
        ModrinthRepository.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null || !Array.isArray(raw)) {
      return ResultFactory.failure<RemoteModVersion[]>(
        'MODRINTH_INVALID_RESPONSE',
        'Modrinth 版本列表响应格式无效'
      );
    }
    const versions: RemoteModVersion[] = [];
    for (const entry of raw) {
      if (entry === undefined || entry === null) {
        continue;
      }
      const versionId: string = entry.id !== undefined ? entry.id : '';
      if (versionId.length === 0) {
        continue;
      }
      const gameVersions: string[] = [];
      if (entry.game_versions !== undefined && Array.isArray(entry.game_versions)) {
        for (const version of entry.game_versions) {
          if (typeof version === 'string') {
            gameVersions.push(version);
          }
        }
      }
      const loaders: string[] = [];
      if (entry.loaders !== undefined && Array.isArray(entry.loaders)) {
        for (const loaderName of entry.loaders) {
          if (typeof loaderName === 'string') {
            loaders.push(loaderName);
          }
        }
      }
      const files: RemoteModFile[] = [];
      if (entry.files !== undefined && Array.isArray(entry.files)) {
        for (const rawFile of entry.files) {
          if (rawFile === undefined || rawFile === null) {
            continue;
          }
          const url: string = rawFile.url !== undefined ? rawFile.url : '';
          if (url.length === 0) {
            continue;
          }
          const fileName: string = rawFile.filename !== undefined && rawFile.filename.length > 0
            ? rawFile.filename
            : PathUtils.basename(url);
          const file: RemoteModFile = {
            fileName: fileName,
            url: url,
            sizeBytes: typeof rawFile.size === 'number' && rawFile.size >= 0 ? rawFile.size : 0,
            primary: rawFile.primary === true
          };
          if (rawFile.hashes !== undefined && rawFile.hashes !== null &&
            rawFile.hashes.sha1 !== undefined && rawFile.hashes.sha1.length > 0) {
            file.sha1 = rawFile.hashes.sha1.toLowerCase();
          }
          files.push(file);
        }
      }
      const version: RemoteModVersion = {
        versionId: versionId,
        projectId: entry.project_id !== undefined && entry.project_id.length > 0
          ? entry.project_id
          : trimmedId,
        name: entry.name !== undefined && entry.name.length > 0
          ? entry.name
          : (entry.version_number !== undefined ? entry.version_number : versionId),
        versionNumber: entry.version_number !== undefined ? entry.version_number : '',
        gameVersions: gameVersions,
        loaders: loaders,
        files: files,
        datePublished: entry.date_published !== undefined ? entry.date_published : ''
      };
      versions.push(version);
    }
    return ResultFactory.success<RemoteModVersion[]>(versions);
  }

  public async downloadModVersion(
    version: RemoteModVersion,
    modsDir: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<LocalModInfo>> {
    if (version.files === undefined || version.files.length === 0) {
      return ResultFactory.failure<LocalModInfo>(
        'MODRINTH_NO_FILES',
        `Modrinth 版本 ${version.versionId} 没有可下载文件`
      );
    }
    let selected: RemoteModFile | undefined = undefined;
    for (const file of version.files) {
      if (file !== undefined && file !== null && file.primary === true) {
        selected = file;
        break;
      }
    }
    if (selected === undefined) {
      for (const file of version.files) {
        if (file !== undefined && file !== null) {
          selected = file;
          break;
        }
      }
    }
    if (selected === undefined || selected.url.trim().length === 0) {
      return ResultFactory.failure<LocalModInfo>(
        'MODRINTH_NO_FILES',
        `Modrinth 版本 ${version.versionId} 缺少有效下载地址`
      );
    }
    const trimmedModsDir: string = modsDir.trim();
    if (trimmedModsDir.length === 0) {
      return ResultFactory.failure<LocalModInfo>(
        'MODRINTH_INVALID_MODS_DIR',
        'Mods 目录路径为空'
      );
    }
    const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(trimmedModsDir);
    if (!dirResult.ok) {
      return ModrinthRepository.copyFailure<LocalModInfo>(
        dirResult,
        'MODRINTH_MODS_DIR_FAILED',
        `无法创建 Mods 目录: ${trimmedModsDir}`
      );
    }
    const canonicalDir: string = PathUtils.normalize(trimmedModsDir);
    const safeFileName: string = PathUtils.basename(selected.fileName.trim());
    if (safeFileName.length === 0) {
      return ResultFactory.failure<LocalModInfo>(
        'MODRINTH_INVALID_FILE_NAME',
        'Modrinth 文件名为空'
      );
    }
    const destinationPath: string | undefined =
      PathUtils.tryResolveWithin(canonicalDir, safeFileName);
    if (destinationPath === undefined) {
      return ResultFactory.failure<LocalModInfo>(
        'MODRINTH_INVALID_FILE_NAME',
        `Modrinth 文件名非法: ${selected.fileName}`
      );
    }

    const task: DownloadTaskItem = {
      id: 'modrinth:' + version.versionId + ':' + safeFileName,
      url: selected.url.trim(),
      destinationPath: destinationPath
    };
    if (selected.sha1 !== undefined &&
      ModrinthRepository.isValidSha1(selected.sha1)) {
      task.expectedSha1 = selected.sha1.toLowerCase();
    }
    if (selected.sizeBytes > 0) {
      task.expectedSize = selected.sizeBytes;
    }
    const options: DownloadOptions = {
      maxConcurrency: 1,
      maxRetries: 2,
      timeoutMs: this.timeoutMs,
      verifySha1: true
    };
    const downloadResult: CoreResult<string> =
      await this.scheduler.downloadFile(task, options, token, onProgress);
    if (!downloadResult.ok) {
      return ModrinthRepository.copyFailure<LocalModInfo>(
        downloadResult,
        'MODRINTH_DOWNLOAD_FAILED',
        `下载 Modrinth 文件失败: ${safeFileName}`
      );
    }

    // Prefer LocalModManager parsing so the result matches scanMods().
    const scanResult: CoreResult<LocalModInfo[]> =
      await this.modManager.scanMods(canonicalDir);
    if (scanResult.ok && scanResult.data !== undefined) {
      for (const mod of scanResult.data) {
        if (PathUtils.normalize(mod.filePath) === destinationPath) {
          return ResultFactory.success<LocalModInfo>(mod);
        }
      }
    }
    const directResult: CoreResult<LocalModInfo> =
      await ZipMetadataReader.readModInfo(destinationPath, true);
    if (directResult.ok && directResult.data !== undefined) {
      return directResult;
    }
    return ResultFactory.success<LocalModInfo>(
      await ModrinthRepository.createFallbackInfo(destinationPath, safeFileName)
    );
  }

  // ---------------------------------------------------------------------------
  // HTTP / mapping helpers
  // ---------------------------------------------------------------------------

  private async httpGet(url: string): Promise<ModrinthHttpResult> {
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'User-Agent': MODRINTH_USER_AGENT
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
        errorMessage: ModrinthRepository.describeError(error as Object)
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

  private static loaderFacet(loader: ModLoaderType | undefined): string {
    if (loader === undefined) {
      return '';
    }
    if (loader === ModLoaderType.FABRIC || loader === ModLoaderType.QUILT ||
      loader === ModLoaderType.FORGE || loader === ModLoaderType.NEOFORGE) {
      return loader;
    }
    return '';
  }

  private static mapSortBy(sortBy: 'relevance' | 'downloads' | 'updated' | 'newest'): string {
    if (sortBy === 'downloads') {
      return 'downloads';
    }
    if (sortBy === 'updated') {
      return 'updated';
    }
    if (sortBy === 'newest') {
      return 'newest';
    }
    return 'relevance';
  }

  private static isLoaderCategory(category: string): boolean {
    const lower: string = category.toLowerCase();
    return lower === 'fabric' || lower === 'quilt' || lower === 'forge' ||
      lower === 'neoforge' || lower === 'vanilla' || lower === 'liteloader' ||
      lower === 'modloader' || lower === 'rift';
  }

  private static isValidSha1(value: string): boolean {
    const trimmed: string = value.trim();
    if (trimmed.length !== SHA1_HEX_LENGTH) {
      return false;
    }
    for (let i = 0; i < trimmed.length; i++) {
      const ch: string = trimmed.charAt(i).toLowerCase();
      const isDigit: boolean = ch >= '0' && ch <= '9';
      const isHex: boolean = ch >= 'a' && ch <= 'f';
      if (!isDigit && !isHex) {
        return false;
      }
    }
    return true;
  }

  private static async createFallbackInfo(filePath: string, fileName: string): Promise<LocalModInfo> {
    let baseName: string = fileName;
    const lower: string = baseName.toLowerCase();
    if (lower.endsWith('.jar.disabled')) {
      baseName = baseName.substring(0, baseName.length - 13);
    } else if (lower.endsWith('.jar')) {
      baseName = baseName.substring(0, baseName.length - 4);
    }
    if (baseName.length === 0) {
      baseName = fileName;
    }
    const sizeResult: CoreResult<number> = await FileSystemHelper.getFileSize(filePath);
    const size: number = (sizeResult.ok && sizeResult.data !== undefined) ? sizeResult.data : 0;
    const info: LocalModInfo = {
      fileName: fileName,
      filePath: filePath,
      fileSizeBytes: size,
      enabled: !lower.endsWith('.jar.disabled'),
      modId: baseName,
      displayName: baseName,
      version: '',
      description: '',
      authors: [],
      loader: ModLoaderType.UNKNOWN
    };
    return info;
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
