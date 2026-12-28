import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CoreResult, ResultFactory } from '../common/CoreTypes';
import { HmclLogger } from '../common/HmclLogger';
import {
  IDownloadProvider,
  MinecraftReleaseType,
  VersionManifest,
  VersionSummary
} from './DownloadModels';

const DEFAULT_TIMEOUT_MS: number = 30000;
const VERSION_LIST_USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; VersionListService)';

interface RawVersionManifestLatest {
  release?: string;
  snapshot?: string;
}

interface RawVersionSummary {
  id?: string;
  type?: string;
  url?: string;
  time?: string;
  releaseTime?: string;
  sha1?: string;
}

interface RawVersionManifest {
  latest?: RawVersionManifestLatest;
  versions?: RawVersionSummary[];
}

interface VersionListHttpResult {
  completed: boolean;
  status: number;
  body: string;
  errorMessage: string;
}

/**
 * Downloads, validates and caches Mojang's version_manifest_v2.json through the
 * configured download provider (official or BMCLAPI mirror).
 */
export class VersionListService {
  private readonly provider: IDownloadProvider;
  private readonly timeoutMs: number;
  private cachedManifest: VersionManifest | undefined = undefined;
  private cacheTimeMs: number = 0;

  public constructor(provider: IDownloadProvider, timeoutMs: number = DEFAULT_TIMEOUT_MS) {
    this.provider = provider;
    if (timeoutMs > 0) {
      this.timeoutMs = Math.floor(timeoutMs);
    } else {
      this.timeoutMs = DEFAULT_TIMEOUT_MS;
    }
  }

  public getProvider(): IDownloadProvider {
    return this.provider;
  }

  /**
   * Return the cached manifest or download it. forceRefresh bypasses the cache.
   */
  public async fetchManifest(forceRefresh: boolean = false): Promise<CoreResult<VersionManifest>> {
    if (!forceRefresh && this.cachedManifest !== undefined) {
      return ResultFactory.success<VersionManifest>(
        VersionListService.cloneManifest(this.cachedManifest)
      );
    }
    const url: string = this.provider.getVersionManifestUrl();
    if (url.trim().length === 0) {
      return ResultFactory.failure<VersionManifest>(
        'VERSION_MANIFEST_INVALID_URL',
        '版本清单地址为空，请检查下载源配置'
      );
    }
    const httpResult: VersionListHttpResult = await this.httpGet(url);
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'VersionListService',
        `拉取版本清单网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<VersionManifest>(
        'VERSION_MANIFEST_NETWORK_ERROR',
        `拉取版本清单失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      HmclLogger.getInstance().warn(
        'VersionListService',
        `拉取版本清单失败 (HTTP ${httpResult.status})`
      );
      return ResultFactory.failure<VersionManifest>(
        'VERSION_MANIFEST_HTTP_ERROR',
        `拉取版本清单失败 (HTTP ${httpResult.status})`
      );
    }
    const parsed: CoreResult<VersionManifest> =
      VersionListService.parseManifest(httpResult.body);
    if (!parsed.ok || parsed.data === undefined) {
      return parsed;
    }
    this.cachedManifest = VersionListService.cloneManifest(parsed.data);
    this.cacheTimeMs = Date.now();
    HmclLogger.getInstance().info(
      'VersionListService',
      `版本清单已更新: ${parsed.data.versions.length} 个版本`
    );
    return ResultFactory.success<VersionManifest>(
      VersionListService.cloneManifest(parsed.data)
    );
  }

  /**
   * Alias for fetchManifest().
   */
  public async getVersionManifest(forceRefresh: boolean = false): Promise<CoreResult<VersionManifest>> {
    return await this.fetchManifest(forceRefresh);
  }

  public async refreshManifest(): Promise<CoreResult<VersionManifest>> {
    return await this.fetchManifest(true);
  }

  public getCachedManifest(): VersionManifest | undefined {
    if (this.cachedManifest === undefined) {
      return undefined;
    }
    return VersionListService.cloneManifest(this.cachedManifest);
  }

  public getCacheTimeMs(): number {
    return this.cacheTimeMs;
  }

  public invalidateCache(): void {
    this.cachedManifest = undefined;
    this.cacheTimeMs = 0;
  }

  /**
   * Filter a manifest by release type and a case-insensitive id keyword.
   */
  public filterVersions(
    manifest: VersionManifest,
    type?: MinecraftReleaseType,
    keyword: string = ''
  ): VersionSummary[] {
    const needle: string = keyword.trim().toLowerCase();
    const result: VersionSummary[] = [];
    for (const version of manifest.versions) {
      if (type !== undefined && version.type !== type) {
        continue;
      }
      if (needle.length > 0 && version.id.toLowerCase().indexOf(needle) < 0) {
        continue;
      }
      result.push(VersionListService.cloneSummary(version));
    }
    return result;
  }

  /**
   * Fetch (or reuse cached) manifest and return filtered versions.
   */
  public async listVersions(
    type?: MinecraftReleaseType,
    keyword: string = '',
    forceRefresh: boolean = false
  ): Promise<CoreResult<VersionSummary[]>> {
    const manifestResult: CoreResult<VersionManifest> =
      await this.fetchManifest(forceRefresh);
    if (!manifestResult.ok || manifestResult.data === undefined) {
      if (manifestResult.error !== undefined) {
        return ResultFactory.failure<VersionSummary[]>(
          manifestResult.error.code,
          manifestResult.error.message,
          manifestResult.error.detail
        );
      }
      return ResultFactory.failure<VersionSummary[]>('VERSION_MANIFEST_FAILED', '拉取版本清单失败');
    }
    return ResultFactory.success<VersionSummary[]>(
      this.filterVersions(manifestResult.data, type, keyword)
    );
  }

  public async searchVersions(
    keyword: string,
    type?: MinecraftReleaseType
  ): Promise<CoreResult<VersionSummary[]>> {
    return await this.listVersions(type, keyword, false);
  }

  private async httpGet(url: string): Promise<VersionListHttpResult> {
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'User-Agent': VERSION_LIST_USER_AGENT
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
        errorMessage: VersionListService.describeError(error as Object)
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

  private static parseManifest(body: string): CoreResult<VersionManifest> {
    let raw: RawVersionManifest;
    try {
      raw = JSON.parse(body) as RawVersionManifest;
    } catch (error) {
      return ResultFactory.failure<VersionManifest>(
        'VERSION_MANIFEST_PARSE_FAILED',
        '版本清单不是有效 JSON',
        VersionListService.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null || raw.versions === undefined ||
      !Array.isArray(raw.versions)) {
      return ResultFactory.failure<VersionManifest>(
        'VERSION_MANIFEST_PARSE_FAILED',
        '版本清单格式无效：缺少 versions 数组'
      );
    }
    let latestRelease: string = '';
    let latestSnapshot: string = '';
    if (raw.latest !== undefined && raw.latest !== null) {
      if (raw.latest.release !== undefined && typeof raw.latest.release === 'string') {
        latestRelease = raw.latest.release;
      }
      if (raw.latest.snapshot !== undefined && typeof raw.latest.snapshot === 'string') {
        latestSnapshot = raw.latest.snapshot;
      }
    }
    const versions: VersionSummary[] = [];
    for (const entry of raw.versions) {
      if (entry === undefined || entry === null) {
        continue;
      }
      if (typeof entry.id !== 'string' || entry.id.length === 0 ||
        typeof entry.url !== 'string' || entry.url.length === 0) {
        continue;
      }
      const releaseType: MinecraftReleaseType | undefined =
        VersionListService.parseReleaseType(entry.type);
      if (releaseType === undefined) {
        continue;
      }
      const summary: VersionSummary = {
        id: entry.id,
        type: releaseType,
        url: entry.url,
        time: typeof entry.time === 'string' ? entry.time : '',
        releaseTime: typeof entry.releaseTime === 'string' ? entry.releaseTime : ''
      };
      if (entry.sha1 !== undefined && entry.sha1.length > 0) {
        summary.sha1 = entry.sha1;
      }
      versions.push(summary);
    }
    const manifest: VersionManifest = {
      latestRelease: latestRelease,
      latestSnapshot: latestSnapshot,
      versions: versions
    };
    return ResultFactory.success<VersionManifest>(manifest);
  }

  private static parseReleaseType(rawType: string | undefined): MinecraftReleaseType | undefined {
    if (rawType === undefined) {
      return undefined;
    }
    if (rawType === MinecraftReleaseType.RELEASE) {
      return MinecraftReleaseType.RELEASE;
    }
    if (rawType === MinecraftReleaseType.SNAPSHOT) {
      return MinecraftReleaseType.SNAPSHOT;
    }
    if (rawType === MinecraftReleaseType.OLD_BETA) {
      return MinecraftReleaseType.OLD_BETA;
    }
    if (rawType === MinecraftReleaseType.OLD_ALPHA) {
      return MinecraftReleaseType.OLD_ALPHA;
    }
    return undefined;
  }

  private static cloneSummary(version: VersionSummary): VersionSummary {
    const copy: VersionSummary = {
      id: version.id,
      type: version.type,
      url: version.url,
      time: version.time,
      releaseTime: version.releaseTime
    };
    if (version.sha1 !== undefined) {
      copy.sha1 = version.sha1;
    }
    return copy;
  }

  private static cloneManifest(manifest: VersionManifest): VersionManifest {
    const versions: VersionSummary[] = [];
    for (const version of manifest.versions) {
      versions.push(VersionListService.cloneSummary(version));
    }
    const copy: VersionManifest = {
      latestRelease: manifest.latestRelease,
      latestSnapshot: manifest.latestSnapshot,
      versions: versions
    };
    return copy;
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
