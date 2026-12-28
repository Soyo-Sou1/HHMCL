import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CoreResult, ResultFactory } from '../common/CoreTypes';
import { PureHashUtils } from '../common/HashUtils';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import {
  AccountProfile,
  AccountType,
  AuthlibServerMeta,
  IAuthlibInjectorService
} from './AuthModels';
import { SkinService } from './SkinService';

const DEFAULT_TIMEOUT_MS: number = 30000;
const MAX_ALI_REDIRECTS: number = 5;
const ALI_HEADER_NAME: string = 'X-Authlib-Injector-API-Location';
const USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; Authlib-Injector)';

interface SimpleHttpResult {
  completed: boolean;
  status: number;
  body: string;
  header: Object;
  errorMessage: string;
}

interface AuthlibMetaInfo {
  serverName?: string;
  implementationName?: string;
  implementationVersion?: string;
}

interface AuthlibRawMeta {
  meta?: AuthlibMetaInfo;
  skinDomains?: string[];
  signaturePublicKey?: string;
}

interface YggdrasilAgent {
  name: string;
  version: number;
}

interface YggdrasilAuthenticateRequest {
  agent: YggdrasilAgent;
  username: string;
  password: string;
  requestUser: boolean;
}

interface YggdrasilRefreshRequest {
  accessToken: string;
  clientToken?: string;
}

interface YggdrasilProfile {
  id?: string;
  name?: string;
}

interface YggdrasilAuthenticateResponse {
  accessToken?: string;
  clientToken?: string;
  availableProfiles?: YggdrasilProfile[];
  selectedProfile?: YggdrasilProfile;
}

interface YggdrasilRefreshResponse {
  accessToken?: string;
  clientToken?: string;
  selectedProfile?: YggdrasilProfile;
}

interface YggdrasilErrorResponse {
  error?: string;
  errorMessage?: string;
  errorMessageKey?: string;
}

/**
 * Authlib-Injector / Yggdrasil authentication service.
 *
 * fetchServerMeta() implements API Location Indication (ALI): a server may
 * answer any URL with the X-Authlib-Injector-API-Location header (absolute,
 * root-relative or path-relative); the client follows it to the real API root
 * and parses the metadata document there. Metadata location headers are
 * followed for at most MAX_ALI_REDIRECTS hops with loop detection.
 */
export class AuthlibInjectorService implements IAuthlibInjectorService {
  private readonly timeoutMs: number;
  private readonly skinService: SkinService;

  public constructor(timeoutMs: number = DEFAULT_TIMEOUT_MS) {
    if (timeoutMs > 0) {
      this.timeoutMs = Math.floor(timeoutMs);
    } else {
      this.timeoutMs = DEFAULT_TIMEOUT_MS;
    }
    this.skinService = new SkinService(undefined, this.timeoutMs);
  }

  public async fetchServerMeta(rawApiUrl: string): Promise<CoreResult<AuthlibServerMeta>> {
    const initialUrl: string | undefined =
      AuthlibInjectorService.normalizeApiUrl(rawApiUrl);
    if (initialUrl === undefined) {
      return ResultFactory.failure<AuthlibServerMeta>(
        'AUTHLIB_INVALID_URL',
        '外置登录 API 地址无效'
      );
    }

    let currentUrl: string = initialUrl;
    const visited: string[] = [];
    for (let hop = 0; hop <= MAX_ALI_REDIRECTS; hop++) {
      const canonicalCurrent: string =
        AuthlibInjectorService.stripTrailingSlash(currentUrl);
      if (visited.indexOf(canonicalCurrent) >= 0) {
        return ResultFactory.failure<AuthlibServerMeta>(
          'AUTHLIB_ALI_LOOP',
          'ALI 重定向形成循环，无法确定外置登录 API 根地址'
        );
      }
      visited.push(canonicalCurrent);

      const response: SimpleHttpResult = await this.httpGet(currentUrl);
      if (!response.completed) {
        HmclLogger.getInstance().error(
          'AuthlibInjectorService',
          `获取服务器元数据网络失败: ${response.errorMessage}`
        );
        return ResultFactory.failure<AuthlibServerMeta>(
          'AUTHLIB_NETWORK_ERROR',
          `无法连接外置登录服务器: ${response.errorMessage}`
        );
      }

      // ALI may be present on non-2xx responses too (e.g. GET / -> 404 with
      // the API location header), so inspect the header before status checks.
      const aliHeader: string | undefined =
        AuthlibInjectorService.getHeaderValue(response.header, ALI_HEADER_NAME);
      if (aliHeader !== undefined && aliHeader.trim().length > 0) {
        const resolved: string | undefined =
          AuthlibInjectorService.resolveRelativeUrl(currentUrl, aliHeader.trim());
        if (resolved === undefined) {
          return ResultFactory.failure<AuthlibServerMeta>(
            'AUTHLIB_INVALID_ALI_HEADER',
            `服务器返回了无法解析的 ALI 地址: ${aliHeader}`
          );
        }
        const canonicalResolved: string =
          AuthlibInjectorService.stripTrailingSlash(resolved);
        if (canonicalResolved.length > 0 && canonicalResolved !== canonicalCurrent) {
          currentUrl = resolved;
          continue;
        }
        // Header points back to the same API root: use this response body.
      }

      if (response.status < 200 || response.status >= 300) {
        return ResultFactory.failure<AuthlibServerMeta>(
          'AUTHLIB_META_HTTP_ERROR',
          `获取外置登录服务器元数据失败 (HTTP ${response.status})`
        );
      }
      return AuthlibInjectorService.parseServerMeta(response.body, canonicalCurrent);
    }
    return ResultFactory.failure<AuthlibServerMeta>(
      'AUTHLIB_ALI_TOO_MANY_REDIRECTS',
      'ALI 重定向次数过多，无法确定外置登录 API 根地址'
    );
  }

  public async loginWithPassword(
    apiRoot: string,
    emailOrUsername: string,
    password: string
  ): Promise<CoreResult<AccountProfile[]>> {
    const normalizedRoot: string | undefined =
      AuthlibInjectorService.normalizeApiUrl(apiRoot);
    if (normalizedRoot === undefined) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_INVALID_API_ROOT',
        '外置登录 API 根地址无效'
      );
    }
    const canonicalRoot: string =
      AuthlibInjectorService.stripTrailingSlash(normalizedRoot);
    const username: string = emailOrUsername.trim();
    if (username.length === 0) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_INVALID_INPUT',
        '外置登录账号（邮箱或用户名）不能为空'
      );
    }
    if (password.length === 0) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_INVALID_INPUT',
        '外置登录密码不能为空'
      );
    }

    const agent: YggdrasilAgent = { name: 'Minecraft', version: 1 };
    const requestBody: YggdrasilAuthenticateRequest = {
      agent: agent,
      username: username,
      password: password,
      requestUser: true
    };
    const endpoint: string = canonicalRoot + '/authserver/authenticate';
    const response: SimpleHttpResult =
      await this.httpPostJson(endpoint, JSON.stringify(requestBody));
    if (!response.completed) {
      HmclLogger.getInstance().warn(
        'AuthlibInjectorService',
        `外置登录网络失败: ${response.errorMessage}`
      );
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_NETWORK_ERROR',
        `无法连接外置登录服务器: ${response.errorMessage}`
      );
    }
    if (response.status < 200 || response.status >= 300) {
      const errorInfo: string =
        AuthlibInjectorService.extractYggdrasilError(response.body, response.status);
      HmclLogger.getInstance().warn(
        'AuthlibInjectorService',
        `外置登录认证失败 (HTTP ${response.status}): ${errorInfo}`
      );
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_AUTH_FAILED',
        `外置登录失败: ${errorInfo}`
      );
    }

    let parsed: YggdrasilAuthenticateResponse;
    try {
      parsed = JSON.parse(response.body) as YggdrasilAuthenticateResponse;
    } catch (error) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_INVALID_RESPONSE',
        '外置登录服务器返回了无效 JSON',
        AuthlibInjectorService.describeError(error as Object)
      );
    }
    if (parsed === undefined || parsed === null) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_INVALID_RESPONSE',
        '外置登录服务器返回了空响应'
      );
    }
    const accessToken: string =
      parsed.accessToken !== undefined ? parsed.accessToken : '';
    if (accessToken.length === 0) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_INVALID_RESPONSE',
        '外置登录响应缺少 accessToken'
      );
    }
    const clientToken: string =
      parsed.clientToken !== undefined ? parsed.clientToken : '';

    const profiles: YggdrasilProfile[] = [];
    if (parsed.availableProfiles !== undefined && Array.isArray(parsed.availableProfiles)) {
      for (const profile of parsed.availableProfiles) {
        profiles.push(profile);
      }
    }
    if (profiles.length === 0 && parsed.selectedProfile !== undefined) {
      profiles.push(parsed.selectedProfile);
    }
    if (profiles.length === 0) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_NO_PROFILES',
        '外置登录成功，但该账号没有可用的游戏角色（availableProfiles 为空）'
      );
    }

    const now: number = Date.now();
    const serverTag: string =
      PureHashUtils.sha1Text(canonicalRoot).substring(0, 8);
    const accounts: AccountProfile[] = [];
    for (const profile of profiles) {
      if (profile === undefined || profile === null) {
        continue;
      }
      const rawId: string = profile.id !== undefined ? profile.id : '';
      const displayName: string = profile.name !== undefined ? profile.name : '';
      if (rawId.length === 0 || displayName.length === 0) {
        continue;
      }
      const compactUuid: string = AuthlibInjectorService.normalizeUuidCompact(rawId);
      const account: AccountProfile = {
        id: 'authlib-' + serverTag + '-' + compactUuid,
        type: AccountType.AUTHLIB_INJECTOR,
        username: displayName,
        uuid: compactUuid,
        accessToken: accessToken,
        authServerUrl: canonicalRoot,
        selected: false,
        createdAt: now,
        updatedAt: now
      };
      if (clientToken.length > 0) {
        account.refreshToken = clientToken;
      }
      // Best-effort: fill skinUrl from the session-server profile endpoint.
      // Failure must not fail the login.
      await this.applyProfileSkinUrl(account, canonicalRoot);
      accounts.push(account);
    }
    if (accounts.length === 0) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTHLIB_NO_PROFILES',
        '外置登录响应中的角色信息不完整（缺少 id 或 name）'
      );
    }
    HmclLogger.getInstance().info(
      'AuthlibInjectorService',
      `外置登录成功: ${accounts.length} 个角色 (${canonicalRoot})`
    );
    return ResultFactory.success<AccountProfile[]>(accounts);
  }

  public async refreshToken(account: AccountProfile): Promise<CoreResult<AccountProfile>> {
    if (account.type !== AccountType.AUTHLIB_INJECTOR) {
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_INVALID_ACCOUNT',
        '仅外置登录（authlib-injector）账号支持刷新令牌'
      );
    }
    const rawServerUrl: string =
      account.authServerUrl !== undefined ? account.authServerUrl : '';
    const normalizedRoot: string | undefined =
      AuthlibInjectorService.normalizeApiUrl(rawServerUrl);
    if (normalizedRoot === undefined) {
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_INVALID_API_ROOT',
        '外置登录账号缺少有效的认证服务器地址'
      );
    }
    const canonicalRoot: string =
      AuthlibInjectorService.stripTrailingSlash(normalizedRoot);
    if (account.accessToken.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_REFRESH_INVALID',
        '外置登录账号缺少 accessToken，无法刷新登录状态'
      );
    }
    const clientToken: string =
      account.refreshToken !== undefined ? account.refreshToken : '';
    const refreshRequest: YggdrasilRefreshRequest = {
      accessToken: account.accessToken
    };
    if (clientToken.length > 0) {
      refreshRequest.clientToken = clientToken;
    }

    const endpoint: string = canonicalRoot + '/authserver/refresh';
    const response: SimpleHttpResult =
      await this.httpPostJson(endpoint, JSON.stringify(refreshRequest));
    if (!response.completed) {
      HmclLogger.getInstance().warn(
        'AuthlibInjectorService',
        `刷新外置登录令牌网络失败: ${response.errorMessage}`
      );
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_NETWORK_ERROR',
        `无法连接外置登录服务器: ${response.errorMessage}`
      );
    }
    if (response.status < 200 || response.status >= 300) {
      const errorInfo: string =
        AuthlibInjectorService.extractYggdrasilError(response.body, response.status);
      HmclLogger.getInstance().warn(
        'AuthlibInjectorService',
        `刷新外置登录令牌失败 (HTTP ${response.status}): ${errorInfo}`
      );
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_REFRESH_FAILED',
        `刷新外置登录令牌失败: ${errorInfo}`
      );
    }

    let parsed: YggdrasilRefreshResponse;
    try {
      parsed = JSON.parse(response.body) as YggdrasilRefreshResponse;
    } catch (error) {
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_INVALID_RESPONSE',
        '刷新外置登录令牌时服务器返回了无效 JSON',
        AuthlibInjectorService.describeError(error as Object)
      );
    }
    if (parsed === undefined || parsed === null) {
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_INVALID_RESPONSE',
        '刷新外置登录令牌时服务器返回了空响应'
      );
    }
    const newAccessToken: string =
      parsed.accessToken !== undefined ? parsed.accessToken : '';
    if (newAccessToken.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'AUTHLIB_INVALID_RESPONSE',
        '刷新外置登录令牌的响应缺少 accessToken'
      );
    }

    const updated: AccountProfile = AuthlibInjectorService.cloneProfile(account);
    updated.accessToken = newAccessToken;
    if (parsed.clientToken !== undefined && parsed.clientToken.length > 0) {
      updated.refreshToken = parsed.clientToken;
    }
    if (parsed.selectedProfile !== undefined) {
      const profileId: string =
        parsed.selectedProfile.id !== undefined ? parsed.selectedProfile.id : '';
      const profileName: string =
        parsed.selectedProfile.name !== undefined ? parsed.selectedProfile.name : '';
      if (profileId.length > 0) {
        updated.uuid = AuthlibInjectorService.normalizeUuidCompact(profileId);
      }
      if (profileName.length > 0) {
        updated.username = profileName;
      }
    }
    updated.type = AccountType.AUTHLIB_INJECTOR;
    updated.authServerUrl = canonicalRoot;
    if (updated.id.length === 0) {
      const serverTag: string =
        PureHashUtils.sha1Text(canonicalRoot).substring(0, 8);
      updated.id = 'authlib-' + serverTag + '-' + updated.uuid;
    }
    // Best-effort: refresh skinUrl from the profile endpoint. On failure or an
    // empty SKIN URL the previous skinUrl copied from account is kept.
    await this.applyProfileSkinUrl(updated, canonicalRoot);
    updated.updatedAt = Date.now();
    HmclLogger.getInstance().info(
      'AuthlibInjectorService',
      `外置登录令牌已刷新: ${updated.username} (${canonicalRoot})`
    );
    return ResultFactory.success<AccountProfile>(updated);
  }

  /**
   * Best-effort lookup of the account's skin URL from the authlib-injector
   * session-server profile endpoint. Any failure is logged and ignored so the
   * login/refresh result stays successful. An empty SKIN URL keeps the
   * existing skinUrl unchanged.
   */
  private async applyProfileSkinUrl(account: AccountProfile, apiRoot: string): Promise<void> {
    try {
      const profileResult: CoreResult<string> =
        await this.skinService.fetchProfileSkinUrl(apiRoot, account.uuid);
      if (!profileResult.ok) {
        const reason: string = profileResult.error !== undefined
          ? profileResult.error.message
          : '未知错误';
        HmclLogger.getInstance().warn(
          'AuthlibInjectorService',
          `获取皮肤地址失败（登录状态不受影响）: ${reason}`
        );
        return;
      }
      const skinUrl: string =
        profileResult.data !== undefined ? profileResult.data.trim() : '';
      if (skinUrl.length > 0) {
        account.skinUrl = skinUrl;
      }
    } catch (error) {
      HmclLogger.getInstance().warn(
        'AuthlibInjectorService',
        `获取皮肤地址异常（登录状态不受影响）: ${AuthlibInjectorService.describeError(error as Object)}`
      );
    }
  }

  // ---------------------------------------------------------------------------
  // HTTP helpers
  // ---------------------------------------------------------------------------

  private async httpGet(url: string): Promise<SimpleHttpResult> {
    const headers: Record<string, string> = {
      'Accept': 'application/json',
      'User-Agent': USER_AGENT
    };
    return await this.sendHttpRequest(url, http.RequestMethod.GET, headers, '');
  }

  private async httpPostJson(url: string, jsonBody: string): Promise<SimpleHttpResult> {
    const headers: Record<string, string> = {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'User-Agent': USER_AGENT
    };
    return await this.sendHttpRequest(url, http.RequestMethod.POST, headers, jsonBody);
  }

  private async sendHttpRequest(
    url: string,
    method: http.RequestMethod,
    headers: Record<string, string>,
    body: string
  ): Promise<SimpleHttpResult> {
    const emptyHeader: Record<string, string> = {};
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const options: http.HttpRequestOptions = {
        method: method,
        header: headers,
        connectTimeout: this.timeoutMs,
        readTimeout: this.timeoutMs,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      };
      if (body.length > 0) {
        options.extraData = body;
      }
      const response: http.HttpResponse = await request.request(url, options);
      let responseBody: string = '';
      if (typeof response.result === 'string') {
        responseBody = response.result;
      }
      let responseHeader: Object = emptyHeader;
      if (response.header !== undefined && response.header !== null) {
        responseHeader = response.header;
      }
      return {
        completed: true,
        status: response.responseCode,
        body: responseBody,
        header: responseHeader,
        errorMessage: ''
      };
    } catch (error) {
      return {
        completed: false,
        status: 0,
        body: '',
        header: emptyHeader,
        errorMessage: AuthlibInjectorService.describeError(error as Object)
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

  // ---------------------------------------------------------------------------
  // ALI / URL helpers
  // ---------------------------------------------------------------------------

  private static normalizeApiUrl(rawApiUrl: string): string | undefined {
    let url: string = rawApiUrl.trim();
    if (url.length === 0) {
      return undefined;
    }
    const lower: string = url.toLowerCase();
    if (lower.startsWith('https://')) {
      url = 'https://' + url.substring(8);
    } else if (lower.startsWith('http://')) {
      url = 'http://' + url.substring(7);
    } else if (url.startsWith('//')) {
      url = 'https:' + url;
    } else if (url.indexOf('://') >= 0) {
      return undefined;
    } else {
      url = 'https://' + url;
    }
    const schemeIndex: number = url.indexOf('://');
    if (schemeIndex <= 0) {
      return undefined;
    }
    const authorityStart: number = schemeIndex + 3;
    if (authorityStart >= url.length) {
      return undefined;
    }
    let authorityEnd: number = url.length;
    for (let i = authorityStart; i < url.length; i++) {
      const ch: string = url.charAt(i);
      if (ch === '/' || ch === '?' || ch === '#') {
        authorityEnd = i;
        break;
      }
    }
    if (authorityEnd <= authorityStart) {
      return undefined;
    }
    return url;
  }

  private static stripTrailingSlash(url: string): string {
    let result: string = url;
    const schemeIndex: number = result.indexOf('://');
    const minimumLength: number = schemeIndex >= 0 ? schemeIndex + 3 : 1;
    while (result.length > minimumLength &&
      result.charAt(result.length - 1) === '/') {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  private static resolveRelativeUrl(baseUrl: string, location: string): string | undefined {
    const loc: string = location.trim();
    if (loc.length === 0) {
      return undefined;
    }
    const lowerLoc: string = loc.toLowerCase();
    if (lowerLoc.startsWith('http://') || lowerLoc.startsWith('https://')) {
      return loc;
    }
    const schemeIndex: number = baseUrl.indexOf('://');
    if (schemeIndex <= 0) {
      return undefined;
    }
    const scheme: string = baseUrl.substring(0, schemeIndex);
    if (loc.startsWith('//')) {
      return scheme + ':' + loc;
    }
    const authorityStart: number = schemeIndex + 3;
    let authorityEnd: number = baseUrl.length;
    for (let i = authorityStart; i < baseUrl.length; i++) {
      const ch: string = baseUrl.charAt(i);
      if (ch === '/' || ch === '?' || ch === '#') {
        authorityEnd = i;
        break;
      }
    }
    if (authorityEnd <= authorityStart) {
      return undefined;
    }
    const origin: string = baseUrl.substring(0, authorityEnd);
    let basePath: string = authorityEnd < baseUrl.length
      ? baseUrl.substring(authorityEnd)
      : '/';
    const baseSuffixIndex: number = AuthlibInjectorService.firstIndexOfAny(basePath, '?#');
    if (baseSuffixIndex >= 0) {
      basePath = basePath.substring(0, baseSuffixIndex);
    }
    if (basePath.length === 0) {
      basePath = '/';
    }
    if (loc.charAt(0) === '?' || loc.charAt(0) === '#') {
      return origin + basePath + loc;
    }
    const suffixIndex: number = AuthlibInjectorService.firstIndexOfAny(loc, '?#');
    const locPath: string = suffixIndex >= 0 ? loc.substring(0, suffixIndex) : loc;
    const suffix: string = suffixIndex >= 0 ? loc.substring(suffixIndex) : '';
    let combinedPath: string = '';
    if (locPath.charAt(0) === '/') {
      combinedPath = locPath;
    } else {
      let baseDir: string = '/';
      if (basePath.endsWith('/')) {
        baseDir = basePath;
      } else {
        const lastSlash: number = basePath.lastIndexOf('/');
        baseDir = lastSlash >= 0 ? basePath.substring(0, lastSlash + 1) : '/';
      }
      combinedPath = baseDir + locPath;
    }
    if (combinedPath.length === 0 || combinedPath.charAt(0) !== '/') {
      combinedPath = '/' + combinedPath;
    }
    let normalizedPath: string = PathUtils.normalize(combinedPath);
    if (locPath.endsWith('/') && normalizedPath.length > 1 &&
      !normalizedPath.endsWith('/')) {
      normalizedPath = normalizedPath + '/';
    }
    return origin + normalizedPath + suffix;
  }

  private static firstIndexOfAny(input: string, characters: string): number {
    let result: number = -1;
    for (let i = 0; i < characters.length; i++) {
      const index: number = input.indexOf(characters.charAt(i));
      if (index >= 0 && (result < 0 || index < result)) {
        result = index;
      }
    }
    return result;
  }

  private static getHeaderValue(header: Object, name: string): string | undefined {
    if (header === undefined || header === null) {
      return undefined;
    }
    const record: Record<string, string> = header as Record<string, string>;
    const keys: string[] = Object.keys(record);
    const target: string = name.toLowerCase();
    for (const key of keys) {
      if (key.toLowerCase() === target) {
        const value: string = record[key];
        if (typeof value === 'string') {
          return value;
        }
        if (value !== undefined && value !== null) {
          return String(value);
        }
      }
    }
    return undefined;
  }

  // ---------------------------------------------------------------------------
  // Parsing / conversion helpers
  // ---------------------------------------------------------------------------

  private static parseServerMeta(body: string, apiRoot: string): CoreResult<AuthlibServerMeta> {
    let raw: AuthlibRawMeta;
    try {
      raw = JSON.parse(body) as AuthlibRawMeta;
    } catch (error) {
      return ResultFactory.failure<AuthlibServerMeta>(
        'AUTHLIB_META_PARSE_FAILED',
        '外置登录服务器元数据不是有效 JSON',
        AuthlibInjectorService.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null || Array.isArray(raw)) {
      return ResultFactory.failure<AuthlibServerMeta>(
        'AUTHLIB_META_PARSE_FAILED',
        '外置登录服务器元数据格式无效'
      );
    }
    let serverName: string = '';
    let implementationName: string = '';
    let implementationVersion: string = '';
    if (raw.meta !== undefined && raw.meta !== null) {
      if (raw.meta.serverName !== undefined && typeof raw.meta.serverName === 'string') {
        serverName = raw.meta.serverName;
      }
      if (raw.meta.implementationName !== undefined &&
        typeof raw.meta.implementationName === 'string') {
        implementationName = raw.meta.implementationName;
      }
      if (raw.meta.implementationVersion !== undefined &&
        typeof raw.meta.implementationVersion === 'string') {
        implementationVersion = raw.meta.implementationVersion;
      }
    }
    const skinDomains: string[] = [];
    if (raw.skinDomains !== undefined && Array.isArray(raw.skinDomains)) {
      for (const domain of raw.skinDomains) {
        if (typeof domain === 'string') {
          skinDomains.push(domain);
        }
      }
    }
    const signaturePublicKey: string =
      raw.signaturePublicKey !== undefined && typeof raw.signaturePublicKey === 'string'
        ? raw.signaturePublicKey
        : '';
    const meta: AuthlibServerMeta = {
      apiRoot: apiRoot,
      serverName: serverName,
      implementationName: implementationName,
      implementationVersion: implementationVersion,
      skinDomains: skinDomains,
      signaturePublicKey: signaturePublicKey
    };
    return ResultFactory.success<AuthlibServerMeta>(meta);
  }

  private static extractYggdrasilError(body: string, status: number): string {
    try {
      const parsed: YggdrasilErrorResponse = JSON.parse(body) as YggdrasilErrorResponse;
      if (parsed !== undefined && parsed !== null) {
        const message: string =
          parsed.errorMessage !== undefined && parsed.errorMessage.length > 0
            ? parsed.errorMessage
            : '';
        const code: string =
          parsed.error !== undefined && parsed.error.length > 0 ? parsed.error : '';
        if (message.length > 0 && code.length > 0) {
          return `${message} (${code})`;
        }
        if (message.length > 0) {
          return message;
        }
        if (code.length > 0) {
          return code;
        }
      }
    } catch (error) {
      // Not JSON: fall back to HTTP status.
    }
    return `HTTP ${status}`;
  }

  private static normalizeUuidCompact(rawId: string): string {
    const compact: string = rawId.trim().split('-').join('').toLowerCase();
    if (compact.length === 0) {
      return rawId.trim().toLowerCase();
    }
    return compact;
  }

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
