import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { AccountProfile, AccountType } from './AuthModels';
import { AuthRepository } from './AuthRepository';

const DEFAULT_TIMEOUT_MS: number = 30000;
const SESSION_PROFILE_PATH: string = '/sessionserver/session/minecraft/profile/';
const MOJANG_SESSION_SERVER_ROOT: string = 'https://sessionserver.mojang.com';
const USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; Authlib-Injector)';
const SERVICE_TAG: string = 'SkinService';

interface SkinProfileProperty {
  name?: string;
  value?: string;
  signature?: string;
}

interface SkinProfileDocument {
  id?: string;
  name?: string;
  properties?: SkinProfileProperty[];
}

interface SkinTextureDescriptor {
  url?: string;
}

interface SkinTextureSet {
  SKIN?: SkinTextureDescriptor;
  CAPE?: SkinTextureDescriptor;
}

interface SkinTexturePayload {
  timestamp?: number;
  profileId?: string;
  profileName?: string;
  textures?: SkinTextureSet;
}

interface SkinHttpTextResult {
  completed: boolean;
  status: number;
  body: string;
  errorMessage: string;
}

interface SkinHttpBinaryResult {
  completed: boolean;
  status: number;
  data: ArrayBuffer | undefined;
  errorMessage: string;
}

/**
 * Downloads and caches Minecraft skin textures for accounts.
 *
 * - Offline accounts never trigger any network request.
 * - Authlib-Injector accounts read the profile document from
 *   `<apiRoot>/sessionserver/session/minecraft/profile/<uuid>`; the saved
 *   account.skinUrl is used as a download fallback when the profile request
 *   (or its parsing) fails.
 * - Microsoft accounts use the saved account.skinUrl when present, otherwise
 *   the Mojang session server profile document is queried.
 *
 * The injected AuthRepository is optional. When present, a freshly discovered
 * skin URL is saved on the latest stored copy of the account so the existing
 * selection/token state is not overwritten by a stale AccountProfile.
 */
export class SkinService {
  private readonly repository: AuthRepository | undefined;
  private readonly timeoutMs: number;

  /**
   * @param repository optional account repository used to persist skinUrl.
   * @param timeoutMs connect/read timeout for skin requests; defaults to 30000.
   */
  public constructor(repository?: AuthRepository, timeoutMs?: number) {
    this.repository = repository;
    if (timeoutMs !== undefined && timeoutMs > 0) {
      this.timeoutMs = Math.floor(timeoutMs);
    } else {
      this.timeoutMs = DEFAULT_TIMEOUT_MS;
    }
  }

  /**
   * Ensure the account's skin texture is cached as `<skinsDir>/<account.id>.png`.
   *
   * Returns:
   * - success(localPngPath) when the account has a skin and the PNG was written;
   * - success('') for offline accounts (without any network request), and for
   *   online accounts whose profile has no downloadable skin URL;
   * - failure(...) when a profile request, parse, download or file write fails.
   *
   * Never throws: every error is converted to a CoreResult failure. When a
   * fresh skin URL is found it is persisted through the injected repository
   * (if any), based on the latest stored account record, and the passed
   * account object's skinUrl is also updated to the freshly resolved value.
   */
  public async ensureAccountSkinCached(
    account: AccountProfile,
    skinsDir: string
  ): Promise<CoreResult<string>> {
    try {
      if (account.type === AccountType.OFFLINE) {
        return ResultFactory.success<string>('');
      }
      if (account.type !== AccountType.AUTHLIB_INJECTOR &&
        account.type !== AccountType.MICROSOFT) {
        return ResultFactory.failure<string>(
          'SKIN_UNSUPPORTED_ACCOUNT_TYPE',
          '不支持的账号类型，无法缓存皮肤'
        );
      }
      if (!SkinService.isValidFileStem(account.id)) {
        return ResultFactory.failure<string>(
          'SKIN_INVALID_ACCOUNT_ID',
          '账号 ID 为空或包含非法路径字符，无法确定皮肤缓存文件名'
        );
      }
      const cacheDir: string = SkinService.normalizeDirectory(skinsDir);
      if (cacheDir.length === 0) {
        return ResultFactory.failure<string>(
          'SKIN_INVALID_DIRECTORY',
          '皮肤缓存目录为空'
        );
      }

      const compactUuid: string = SkinService.normalizeUuid(account.uuid);
      const existingSkinUrl: string =
        account.skinUrl !== undefined ? account.skinUrl.trim() : '';
      let skinUrl: string = existingSkinUrl;
      let fetchedSkinUrl: string = '';

      if (account.type === AccountType.AUTHLIB_INJECTOR) {
        const apiRoot: string =
          account.authServerUrl !== undefined ? account.authServerUrl : '';
        const profileResult: CoreResult<string> =
          await this.fetchProfileSkinUrl(apiRoot, compactUuid);
        if (profileResult.ok) {
          const candidate: string =
            profileResult.data !== undefined ? profileResult.data.trim() : '';
          if (candidate.length > 0) {
            skinUrl = candidate;
            fetchedSkinUrl = candidate;
          }
        } else if (skinUrl.length > 0) {
          // Profile failed, but an earlier skin URL can still be downloaded.
          HmclLogger.getInstance().warn(
            SERVICE_TAG,
            `获取外置登录皮肤地址失败，回退到已保存的皮肤地址: ${SkinService.describeCoreError(profileResult)}`
          );
        } else {
          HmclLogger.getInstance().warn(
            SERVICE_TAG,
            `获取外置登录皮肤地址失败: ${SkinService.describeCoreError(profileResult)}`
          );
          return SkinService.failureFrom<string>(
            profileResult.error,
            'SKIN_PROFILE_FAILED',
            '获取皮肤档案失败'
          );
        }
      } else if (skinUrl.length === 0) {
        const profileResult: CoreResult<string> = await this.fetchProfileSkinUrl(
          MOJANG_SESSION_SERVER_ROOT,
          compactUuid
        );
        if (!profileResult.ok) {
          HmclLogger.getInstance().warn(
            SERVICE_TAG,
            `获取 Microsoft 皮肤地址失败: ${SkinService.describeCoreError(profileResult)}`
          );
          return SkinService.failureFrom<string>(
            profileResult.error,
            'SKIN_PROFILE_FAILED',
            '获取皮肤档案失败'
          );
        }
        const candidate: string =
          profileResult.data !== undefined ? profileResult.data.trim() : '';
        if (candidate.length > 0) {
          skinUrl = candidate;
          fetchedSkinUrl = candidate;
        }
      }

      if (skinUrl.length === 0) {
        // The profile was fetched successfully but contains no skin texture.
        HmclLogger.getInstance().info(
          SERVICE_TAG,
          `账号 ${account.username} 没有可用的皮肤地址，跳过皮肤缓存`
        );
        return ResultFactory.success<string>('');
      }

      if (fetchedSkinUrl.length > 0) {
        // Persist before the PNG download so a transient download failure does
        // not discard a valid skin URL. The repository copy is based on the
        // latest stored record, preserving its selected/token state.
        await this.persistSkinUrl(account, fetchedSkinUrl);
        if (fetchedSkinUrl !== existingSkinUrl) {
          account.skinUrl = fetchedSkinUrl;
        }
      }

      const downloadResult: CoreResult<ArrayBuffer> =
        await this.downloadSkinBytes(skinUrl);
      if (!downloadResult.ok || downloadResult.data === undefined) {
        HmclLogger.getInstance().warn(
          SERVICE_TAG,
          `下载皮肤失败: ${SkinService.describeCoreError(downloadResult)}`
        );
        return SkinService.failureFrom<string>(
          downloadResult.error,
          'SKIN_DOWNLOAD_FAILED',
          '下载皮肤失败'
        );
      }
      const bytes: Uint8Array = new Uint8Array(downloadResult.data);
      if (bytes.byteLength === 0) {
        return ResultFactory.failure<string>('SKIN_DOWNLOAD_EMPTY', '皮肤文件内容为空');
      }

      const ensureDirResult: CoreResult<boolean> =
        await FileSystemHelper.ensureDir(cacheDir);
      if (!ensureDirResult.ok) {
        return SkinService.failureFrom<string>(
          ensureDirResult.error,
          'SKIN_DIRECTORY_FAILED',
          '创建皮肤缓存目录失败'
        );
      }
      const outputPath: string = cacheDir === '/'
        ? '/' + account.id + '.png'
        : cacheDir + '/' + account.id + '.png';
      const writeResult: CoreResult<boolean> =
        await FileSystemHelper.writeBytes(outputPath, bytes);
      if (!writeResult.ok) {
        HmclLogger.getInstance().error(
          SERVICE_TAG,
          `写入皮肤文件失败: ${outputPath} (${SkinService.describeCoreError(writeResult)})`
        );
        return SkinService.failureFrom<string>(
          writeResult.error,
          'SKIN_WRITE_FAILED',
          '写入皮肤文件失败'
        );
      }

      HmclLogger.getInstance().info(SERVICE_TAG, `皮肤已缓存: ${outputPath}`);
      return ResultFactory.success<string>(outputPath);
    } catch (error) {
      return ResultFactory.failure<string>(
        'SKIN_UNEXPECTED_ERROR',
        '缓存账号皮肤失败',
        SkinService.describeError(error as Object)
      );
    }
  }

  /**
   * Fetch and parse the texture (SKIN) URL from a Yggdrasil session-server
   * profile document. Only a GET request is performed; nothing is persisted.
   *
   * Returns:
   * - success(url) when a textures property with a SKIN URL is found;
   * - success('') when the profile is valid but has no skin texture;
   * - failure(...) on invalid arguments, network/HTTP errors or parse errors.
   *
   * Never throws.
   */
  public async fetchProfileSkinUrl(
    apiRoot: string,
    uuid: string
  ): Promise<CoreResult<string>> {
    try {
      const normalizedRoot: string = SkinService.normalizeApiRoot(apiRoot);
      if (normalizedRoot.length === 0) {
        return ResultFactory.failure<string>(
          'SKIN_INVALID_API_ROOT',
          '皮肤档案服务地址无效'
        );
      }
      const compactUuid: string = SkinService.normalizeUuid(uuid);
      if (compactUuid.length === 0) {
        return ResultFactory.failure<string>(
          'SKIN_INVALID_UUID',
          '账号 UUID 为空，无法获取皮肤档案'
        );
      }
      const profilePath: string = normalizedRoot === MOJANG_SESSION_SERVER_ROOT
        ? '/session/minecraft/profile/' : SESSION_PROFILE_PATH;
      const endpoint: string = normalizedRoot + profilePath + compactUuid;
      const response: SkinHttpTextResult = await this.httpGetText(endpoint);
      if (!response.completed) {
        HmclLogger.getInstance().warn(
          SERVICE_TAG,
          `获取皮肤档案网络失败: ${endpoint} (${response.errorMessage})`
        );
        return ResultFactory.failure<string>(
          'SKIN_PROFILE_NETWORK_ERROR',
          `获取皮肤档案网络失败: ${response.errorMessage}`
        );
      }
      if (response.status < 200 || response.status >= 300) {
        HmclLogger.getInstance().warn(
          SERVICE_TAG,
          `获取皮肤档案失败 (HTTP ${response.status}): ${endpoint}`
        );
        return ResultFactory.failure<string>(
          'SKIN_PROFILE_HTTP_ERROR',
          `获取皮肤档案失败 (HTTP ${response.status})`
        );
      }
      return SkinService.parseProfileSkinUrl(response.body);
    } catch (error) {
      return ResultFactory.failure<string>(
        'SKIN_PROFILE_UNEXPECTED_ERROR',
        '获取皮肤档案失败',
        SkinService.describeError(error as Object)
      );
    }
  }

  // ---------------------------------------------------------------------------
  // HTTP helpers
  // ---------------------------------------------------------------------------

  private async httpGetText(url: string): Promise<SkinHttpTextResult> {
    const headers: Record<string, string> = {
      'Accept': 'application/json',
      'User-Agent': USER_AGENT
    };
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: this.timeoutMs,
        readTimeout: this.timeoutMs,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      };
      const response: http.HttpResponse = await request.request(url, options);
      let responseBody: string = '';
      if (typeof response.result === 'string') {
        responseBody = response.result;
      }
      return {
        completed: true,
        status: response.responseCode,
        body: responseBody,
        errorMessage: ''
      };
    } catch (error) {
      return {
        completed: false,
        status: 0,
        body: '',
        errorMessage: SkinService.describeError(error as Object)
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

  private async httpGetBinary(url: string): Promise<SkinHttpBinaryResult> {
    const headers: Record<string, string> = {
      'Accept': 'image/png',
      'Accept-Encoding': 'identity',
      'User-Agent': USER_AGENT
    };
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: this.timeoutMs,
        readTimeout: this.timeoutMs,
        usingCache: false,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      const response: http.HttpResponse = await request.request(url, options);
      let binary: ArrayBuffer | undefined = undefined;
      if (response.result instanceof ArrayBuffer) {
        binary = response.result;
      } else if (response.resultType === http.HttpDataType.ARRAY_BUFFER) {
        binary = response.result as ArrayBuffer;
      }
      return {
        completed: true,
        status: response.responseCode,
        data: binary,
        errorMessage: ''
      };
    } catch (error) {
      return {
        completed: false,
        status: 0,
        data: undefined,
        errorMessage: SkinService.describeError(error as Object)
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

  private async downloadSkinBytes(skinUrl: string): Promise<CoreResult<ArrayBuffer>> {
    const url: string = SkinService.normalizeSkinDownloadUrl(skinUrl);
    if (url.length === 0) {
      return ResultFactory.failure<ArrayBuffer>(
        'SKIN_INVALID_URL',
        '皮肤下载地址无效（仅支持 http/https 地址）'
      );
    }
    const response: SkinHttpBinaryResult = await this.httpGetBinary(url);
    if (!response.completed) {
      return ResultFactory.failure<ArrayBuffer>(
        'SKIN_DOWNLOAD_NETWORK_ERROR',
        `下载皮肤网络失败: ${response.errorMessage}`
      );
    }
    if (response.status < 200 || response.status >= 300) {
      return ResultFactory.failure<ArrayBuffer>(
        'SKIN_DOWNLOAD_HTTP_ERROR',
        `下载皮肤失败 (HTTP ${response.status})`
      );
    }
    if (response.data === undefined || response.data.byteLength <= 0) {
      return ResultFactory.failure<ArrayBuffer>(
        'SKIN_DOWNLOAD_EMPTY',
        '皮肤下载响应为空'
      );
    }
    return ResultFactory.success<ArrayBuffer>(response.data);
  }

  // ---------------------------------------------------------------------------
  // Persistence helpers
  // ---------------------------------------------------------------------------

  /**
   * Store a resolved skin URL on the latest repository copy of the account.
   * Failure to persist is logged and never aborts the skin download.
   */
  private async persistSkinUrl(account: AccountProfile, skinUrl: string): Promise<void> {
    const repository: AuthRepository | undefined = this.repository;
    if (repository === undefined) {
      HmclLogger.getInstance().warn(
        SERVICE_TAG,
        '未注入 AuthRepository，皮肤地址未持久化到账号存储'
      );
      return;
    }
    try {
      const storedAccounts: AccountProfile[] = await repository.listAccounts();
      let stored: AccountProfile | undefined = undefined;
      for (let i = 0; i < storedAccounts.length; i++) {
        if (storedAccounts[i].id === account.id) {
          stored = storedAccounts[i];
          break;
        }
      }
      const base: AccountProfile = stored !== undefined ? stored : account;
      if (base.skinUrl !== undefined && base.skinUrl === skinUrl) {
        return;
      }
      const updated: AccountProfile = SkinService.cloneProfile(base);
      updated.skinUrl = skinUrl;
      await repository.saveAccount(updated);
      HmclLogger.getInstance().info(
        SERVICE_TAG,
        `已持久化账号皮肤地址: ${account.id}`
      );
    } catch (error) {
      HmclLogger.getInstance().warn(
        SERVICE_TAG,
        `持久化账号皮肤地址失败（不影响皮肤缓存）: ${SkinService.describeError(error as Object)}`
      );
    }
  }

  /**
   * Clone all AccountProfile fields explicitly, preserving `selected` and the
   * optional token/server fields (mirrors AuthRepository.cloneProfile).
   */
  private static cloneProfile(account: AccountProfile): AccountProfile {
    const copy: AccountProfile = {
      id: account.id,
      type: account.type,
      username: account.username,
      uuid: account.uuid,
      accessToken: account.accessToken,
      selected: account.selected === true,
      createdAt: account.createdAt,
      updatedAt: account.updatedAt
    };
    if (account.refreshToken !== undefined) {
      copy.refreshToken = account.refreshToken;
    }
    if (account.tokenExpiresAt !== undefined) {
      copy.tokenExpiresAt = account.tokenExpiresAt;
    }
    if (account.authServerUrl !== undefined) {
      copy.authServerUrl = account.authServerUrl;
    }
    if (account.skinUrl !== undefined) {
      copy.skinUrl = account.skinUrl;
    }
    if (account.capeUrl !== undefined) {
      copy.capeUrl = account.capeUrl;
    }
    return copy;
  }

  // ---------------------------------------------------------------------------
  // Parsing / conversion helpers
  // ---------------------------------------------------------------------------

  /**
   * Parse a session-server profile document and return textures.SKIN.url.
   * Missing properties/textures/SKIN yields success(''); malformed JSON,
   * malformed Base64 or malformed textures JSON yields a failure.
   */
  private static parseProfileSkinUrl(body: string): CoreResult<string> {
    if (body.trim().length === 0) {
      return ResultFactory.failure<string>('SKIN_PROFILE_EMPTY', '皮肤档案响应为空');
    }
    let profile: SkinProfileDocument;
    try {
      profile = JSON.parse(body) as SkinProfileDocument;
    } catch (error) {
      return ResultFactory.failure<string>(
        'SKIN_PROFILE_INVALID_JSON',
        '皮肤档案响应不是有效 JSON',
        SkinService.describeError(error as Object)
      );
    }
    if (profile === undefined || profile === null || Array.isArray(profile)) {
      return ResultFactory.failure<string>(
        'SKIN_PROFILE_INVALID_RESPONSE',
        '皮肤档案响应格式无效'
      );
    }
    const properties: SkinProfileProperty[] | undefined = profile.properties;
    if (properties === undefined || properties === null) {
      return ResultFactory.success<string>('');
    }
    if (!Array.isArray(properties)) {
      return ResultFactory.failure<string>(
        'SKIN_PROFILE_INVALID_RESPONSE',
        '皮肤档案 properties 字段格式无效'
      );
    }

    for (let i = 0; i < properties.length; i++) {
      const property: SkinProfileProperty = properties[i];
      if (property === undefined || property === null) {
        continue;
      }
      const propertyName: string =
        property.name !== undefined && typeof property.name === 'string'
          ? property.name
          : '';
      if (propertyName !== 'textures') {
        continue;
      }
      const encodedValue: string =
        property.value !== undefined && typeof property.value === 'string'
          ? property.value.trim()
          : '';
      if (encodedValue.length === 0) {
        continue;
      }

      let textureText: string = '';
      try {
        const helper: util.Base64Helper = new util.Base64Helper();
        const decodedBytes: Uint8Array =
          helper.decodeSync(encodedValue, util.Type.MIME);
        if (decodedBytes === undefined || decodedBytes === null ||
          decodedBytes.byteLength === 0) {
          continue;
        }
        const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
        textureText = decoder.decodeToString(decodedBytes);
      } catch (error) {
        return ResultFactory.failure<string>(
          'SKIN_TEXTURES_DECODE_FAILED',
          '皮肤档案 textures 属性 Base64 解码失败',
          SkinService.describeError(error as Object)
        );
      }
      if (textureText.length === 0) {
        continue;
      }

      let payload: SkinTexturePayload;
      try {
        payload = JSON.parse(textureText) as SkinTexturePayload;
      } catch (error) {
        return ResultFactory.failure<string>(
          'SKIN_TEXTURES_INVALID_JSON',
          '皮肤档案 textures 内容不是有效 JSON',
          SkinService.describeError(error as Object)
        );
      }
      if (payload === undefined || payload === null || Array.isArray(payload)) {
        return ResultFactory.failure<string>(
          'SKIN_TEXTURES_INVALID_RESPONSE',
          '皮肤档案 textures 内容格式无效'
        );
      }
      const textures: SkinTextureSet | undefined = payload.textures;
      if (textures === undefined || textures === null) {
        continue;
      }
      const skin: SkinTextureDescriptor | undefined = textures.SKIN;
      if (skin === undefined || skin === null) {
        continue;
      }
      const skinUrl: string =
        skin.url !== undefined && typeof skin.url === 'string'
          ? skin.url.trim()
          : '';
      if (skinUrl.length > 0) {
        return ResultFactory.success<string>(skinUrl);
      }
    }
    return ResultFactory.success<string>('');
  }

  private static normalizeApiRoot(rawApiRoot: string): string {
    let root: string = rawApiRoot.trim();
    if (root.length === 0) {
      return '';
    }
    const lower: string = root.toLowerCase();
    if (lower.startsWith('https://')) {
      root = 'https://' + root.substring(8);
    } else if (lower.startsWith('http://')) {
      root = 'http://' + root.substring(7);
    } else if (root.startsWith('//')) {
      root = 'https:' + root;
    } else if (root.indexOf('://') >= 0) {
      return '';
    } else {
      root = 'https://' + root;
    }
    const schemeIndex: number = root.indexOf('://');
    const minimumLength: number = schemeIndex + 3;
    if (schemeIndex < 0 || root.length <= minimumLength) {
      return '';
    }
    while (root.length > minimumLength &&
      root.charAt(root.length - 1) === '/') {
      root = root.substring(0, root.length - 1);
    }
    return root;
  }

  private static normalizeSkinDownloadUrl(rawUrl: string): string {
    const url: string = rawUrl.trim();
    if (url.length === 0) {
      return '';
    }
    const lower: string = url.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return url;
    }
    if (url.startsWith('//')) {
      return 'https:' + url;
    }
    return '';
  }

  private static normalizeUuid(rawUuid: string): string {
    return rawUuid.trim().split('-').join('').toLowerCase();
  }

  private static normalizeDirectory(skinsDir: string): string {
    let dir: string = skinsDir.trim();
    while (dir.length > 1 && dir.charAt(dir.length - 1) === '/') {
      dir = dir.substring(0, dir.length - 1);
    }
    return dir;
  }

  private static isValidFileStem(accountId: string): boolean {
    if (accountId.length === 0 || accountId === '.' || accountId === '..') {
      return false;
    }
    if (accountId.indexOf('/') >= 0 || accountId.indexOf('\\') >= 0) {
      return false;
    }
    return true;
  }

  private static describeCoreError<T>(result: CoreResult<T>): string {
    const error: CoreError | undefined = result.error;
    if (error === undefined) {
      return '未知错误';
    }
    if (error.detail !== undefined && error.detail.length > 0) {
      return `${error.message} (${error.detail})`;
    }
    return error.message;
  }

  private static failureFrom<T>(
    error: CoreError | undefined,
    fallbackCode: string,
    fallbackMessage: string
  ): CoreResult<T> {
    if (error !== undefined) {
      return ResultFactory.failure<T>(error.code, error.message, error.detail);
    }
    return ResultFactory.failure<T>(fallbackCode, fallbackMessage);
  }

  private static describeError(error: Object): string {
    if (error === undefined || error === null) {
      return '未知错误';
    }
    const be: BusinessError = error as BusinessError;
    if (typeof be.code === 'number' && typeof be.message === 'string' &&
      be.message.length > 0) {
      return `[${be.code}] ${be.message}`;
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
