import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { HmclLogger } from '../common/HmclLogger';
import {
  AccountProfile,
  AccountType,
  DeviceCodeChallenge,
  IMicrosoftAuthService
} from './AuthModels';

const MS_LIVE_CLIENT_ID: string = '00000000402b5328';
const MS_LIVE_AUTHORIZE_ENDPOINT: string =
  'https://login.live.com/oauth20_authorize.srf';
const MS_LIVE_TOKEN_ENDPOINT: string =
  'https://login.live.com/oauth20_token.srf';
const MS_LIVE_REDIRECT_URI: string =
  'https://login.live.com/oauth20_desktop.srf';
const MS_LIVE_SCOPE: string = 'service::user.auth.xboxlive.com::MBI_SSL';

export const MS_AUTH_MODE_LIVE_WEBVIEW: string = 'live_webview';
export const MS_AUTH_MODE_AZURE_DEVICE_CODE: string = 'azure_device_code';

const MS_DEVICE_CODE_ENDPOINT: string =
  'https://login.microsoftonline.com/consumers/oauth2/v2.0/devicecode';
const MS_TOKEN_ENDPOINT: string =
  'https://login.microsoftonline.com/consumers/oauth2/v2.0/token';
const XBOX_LIVE_AUTH_ENDPOINT: string =
  'https://user.auth.xboxlive.com/user/authenticate';
const XSTS_AUTH_ENDPOINT: string =
  'https://xsts.auth.xboxlive.com/xsts/authorize';
const MINECRAFT_XBOX_LOGIN_ENDPOINT: string =
  'https://api.minecraftservices.com/authentication/login_with_xbox';
const MINECRAFT_PROFILE_ENDPOINT: string =
  'https://api.minecraftservices.com/minecraft/profile';

const MS_SCOPE: string = 'XboxLive.signin offline_access';
const DEVICE_CODE_GRANT_TYPE: string =
  'urn:ietf:params:oauth:grant-type:device_code';
const DEFAULT_TIMEOUT_MS: number = 30000;
const DEFAULT_DEVICE_CODE_TTL_SECONDS: number = 900;
const DEFAULT_POLL_INTERVAL_SECONDS: number = 5;
const DEFAULT_MINECRAFT_TOKEN_TTL_SECONDS: number = 86400;
const MAX_POLL_ITERATIONS: number = 2000;
const USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; Microsoft Auth)';

/**
 * Placeholder Azure application (client) ID.
 *
 * Microsoft device code login requires an Azure app registration owned by the
 * launcher developer. To configure a real one:
 *   1. Open https://portal.azure.com -> Microsoft Entra ID -> App registrations.
 *   2. Create a registration (e.g. "HMCL-Harmony").
 *   3. Supported account types: "Personal Microsoft accounts" (or "Accounts in
 *      any organizational directory and personal Microsoft accounts").
 *   4. Certificates & secrets: do NOT create a client secret (public client).
 *   5. Authentication -> Advanced settings -> "Allow public client flows": Yes.
 *   6. Copy the Application (client) ID and pass it via
 *      new MicrosoftAuthService({ clientId: '<your-client-id>' }) or
 *      service.setClientId('<your-client-id>').
 *
 * The all-zero placeholder is intentionally invalid; requests fail with an
 * invalid_client error from Microsoft until a real ClientId is configured.
 */
export const DEFAULT_MICROSOFT_CLIENT_ID: string =
  '00000000-0000-0000-0000-000000000000';

export interface MicrosoftAuthConfig {
  clientId?: string;
  timeoutMs?: number;
}

interface MicrosoftHttpResult {
  completed: boolean;
  status: number;
  body: string;
  errorMessage: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

interface MsDeviceCodeResponse {
  user_code?: string;
  device_code?: string;
  verification_uri?: string;
  expires_in?: number;
  interval?: number;
  message?: string;
}

interface MsTokenResponse {
  token_type?: string;
  scope?: string;
  expires_in?: number;
  ext_expires_in?: number;
  access_token?: string;
  refresh_token?: string;
  id_token?: string;
}

interface MsOAuthErrorResponse {
  error?: string;
  error_description?: string;
  error_codes?: number[];
  correlation_id?: string;
}

interface MsOAuthErrorInfo {
  code: string;
  description: string;
}

interface XboxAuthProperties {
  AuthMethod: string;
  SiteName: string;
  RpsTicket: string;
}

interface XboxAuthRequest {
  Properties: XboxAuthProperties;
  RelyingParty: string;
  TokenType: string;
}

interface XstsProperties {
  SandboxId: string;
  UserTokens: string[];
}

interface XstsRequest {
  Properties: XstsProperties;
  RelyingParty: string;
  TokenType: string;
}

interface XboxDisplayClaim {
  uhs?: string;
  xid?: string;
}

interface XboxDisplayClaims {
  xui?: XboxDisplayClaim[];
}

interface XboxAuthResponse {
  Token?: string;
  DisplayClaims?: XboxDisplayClaims;
}

interface XstsErrorDetail {
  hasXErr: boolean;
  xerr: number;
  message: string;
  redirect: string;
}

interface XstsErrorDescription {
  code: string;
  message: string;
}

interface MinecraftXboxLoginRequest {
  identityToken: string;
}

interface MinecraftLoginResponse {
  username?: string;
  access_token?: string;
  accessToken?: string;
  token_type?: string;
  tokenType?: string;
  expires_in?: number;
  roles?: string[];
}

interface ServiceErrorResponse {
  Message?: string;
  error?: string;
  errorMessage?: string;
  error_description?: string;
  XErr?: number;
  Redirect?: string;
}

interface MinecraftProfileTexture {
  id?: string;
  state?: string;
  url?: string;
  variant?: string;
}

interface MinecraftProfileResponse {
  id?: string;
  name?: string;
  skins?: MinecraftProfileTexture[];
  capes?: MinecraftProfileTexture[];
}

interface MinecraftSession {
  accessToken: string;
  expiresInSeconds: number;
  profileId: string;
  profileName: string;
  skinUrl: string;
  capeUrl: string;
}

type StatusListener = (stageText: string) => void;

/**
 * Microsoft OAuth 2.0 Device Code Flow + Xbox Live / XSTS / Minecraft login.
 *
 * Flow:
 *   requestDeviceCode() -> user authorizes in browser ->
 *   pollDeviceCodeAndLogin() polls the token endpoint ->
 *   Xbox Live Auth -> XSTS Auth -> Minecraft login_with_xbox ->
 *   Minecraft profile (skin/cape URLs) -> AccountProfile.
 *
 * refreshAccount() uses the saved MSA refresh token and repeats the
 * Xbox Live -> XSTS -> Minecraft -> profile chain.
 */
export class MicrosoftAuthService implements IMicrosoftAuthService {
  private clientId: string;
  private timeoutMs: number;

  public constructor(config?: string | MicrosoftAuthConfig) {
    this.clientId = DEFAULT_MICROSOFT_CLIENT_ID;
    this.timeoutMs = DEFAULT_TIMEOUT_MS;
    if (typeof config === 'string') {
      this.clientId = config.trim();
    } else if (config !== undefined) {
      if (config.clientId !== undefined) {
        this.clientId = config.clientId.trim();
      }
      if (config.timeoutMs !== undefined && config.timeoutMs > 0) {
        this.timeoutMs = Math.floor(config.timeoutMs);
      }
    }
  }

  public getClientId(): string {
    return this.clientId;
  }

  /**
   * Configure the Azure Application (client) ID at runtime.
   */
  public setClientId(clientId: string): void {
    this.clientId = clientId.trim();
  }

  /**
   * Build the official Microsoft Live OAuth authorize URL for WebView login.
   * Uses the public Minecraft client_id (00000000402b5328) so no Azure app
   * registration is required.
   */
  public getLiveAuthorizeUrl(): string {
    return MS_LIVE_AUTHORIZE_ENDPOINT +
      '?client_id=' + encodeURIComponent(MS_LIVE_CLIENT_ID) +
      '&response_type=code' +
      '&scope=' + encodeURIComponent(MS_LIVE_SCOPE) +
      '&redirect_uri=' + encodeURIComponent(MS_LIVE_REDIRECT_URI) +
      '&prompt=select_account';
  }

  /**
   * Complete Microsoft login using an authorization code intercepted from the
   * official Microsoft Live WebView redirect URI.
   */
  public async loginWithLiveAuthCode(
    authCode: string,
    onStatus?: StatusListener
  ): Promise<CoreResult<AccountProfile>> {
    const trimmedCode: string = authCode.trim();
    if (trimmedCode.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_AUTH_CODE_EMPTY',
        'Microsoft 授权码为空，请重新登录'
      );
    }
    this.notifyStatus(onStatus, '正在向 Microsoft 交换访问令牌...');
    const formBody: string =
      'client_id=' + encodeURIComponent(MS_LIVE_CLIENT_ID) +
      '&grant_type=authorization_code' +
      '&code=' + encodeURIComponent(trimmedCode) +
      '&redirect_uri=' + encodeURIComponent(MS_LIVE_REDIRECT_URI) +
      '&scope=' + encodeURIComponent(MS_LIVE_SCOPE);
    const httpResult: MicrosoftHttpResult = await this.sendRequest(
      MS_LIVE_TOKEN_ENDPOINT,
      http.RequestMethod.POST,
      MicrosoftAuthService.formHeaders(),
      formBody
    );
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `交换 Microsoft Live 令牌网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<AccountProfile>(
        'MS_NETWORK_ERROR',
        `交换 Microsoft 访问令牌失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      const oauthError: MsOAuthErrorInfo =
        MicrosoftAuthService.parseOAuthError(httpResult.body, httpResult.status);
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `交换 Microsoft Live 令牌失败 (HTTP ${httpResult.status}): ${oauthError.code} ${oauthError.description}`
      );
      return ResultFactory.failure<AccountProfile>(
        'MS_LIVE_TOKEN_FAILED',
        `交换 Microsoft 访问令牌失败: ${oauthError.description}`,
        oauthError.code
      );
    }
    const tokenResult: CoreResult<MsTokenResponse> =
      MicrosoftAuthService.parseTokenResponse(httpResult.body);
    if (!tokenResult.ok || tokenResult.data === undefined) {
      return MicrosoftAuthService.propagateFailure<AccountProfile>(
        tokenResult,
        'MS_INVALID_RESPONSE',
        'Microsoft Live 令牌响应无效'
      );
    }
    const tokenData: MsTokenResponse = tokenResult.data;
    const msAccessToken: string =
      tokenData.access_token !== undefined ? tokenData.access_token : '';
    if (msAccessToken.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_INVALID_RESPONSE',
        'Microsoft Live 令牌响应缺少 access_token'
      );
    }
    const msRefreshToken: string =
      tokenData.refresh_token !== undefined ? tokenData.refresh_token : '';
    const msExpiresIn: number =
      tokenData.expires_in !== undefined && tokenData.expires_in > 0
        ? tokenData.expires_in
        : 3600;

    // Microsoft Live MBI_SSL tokens require a bare RpsTicket (no "d=" prefix).
    const sessionResult: CoreResult<MinecraftSession> =
      await this.performXboxMinecraftLogin(msAccessToken, msExpiresIn, onStatus, false);
    if (!sessionResult.ok || sessionResult.data === undefined) {
      return MicrosoftAuthService.propagateFailure<AccountProfile>(
        sessionResult,
        'MS_LOGIN_FAILED',
        'Microsoft 登录失败'
      );
    }
    const profile: AccountProfile = this.buildAccountProfile(
      sessionResult.data,
      msRefreshToken,
      undefined,
      MS_AUTH_MODE_LIVE_WEBVIEW
    );
    this.notifyStatus(onStatus, `Microsoft 登录成功，欢迎 ${profile.username}`);
    HmclLogger.getInstance().info(
      'MicrosoftAuthService',
      `Microsoft Live 网页登录成功: ${profile.username}`
    );
    return ResultFactory.success<AccountProfile>(profile);
  }

  public async requestDeviceCode(): Promise<CoreResult<DeviceCodeChallenge>> {
    if (this.clientId.length === 0) {
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_CLIENT_ID_MISSING',
        '未配置 Microsoft Azure 应用 ClientId，请通过 setClientId() 或构造函数配置'
      );
    }
    const headers: Record<string, string> = MicrosoftAuthService.formHeaders();
    const formBody: string = 'client_id=' + encodeURIComponent(this.clientId) +
      '&scope=' + encodeURIComponent(MS_SCOPE);
    const httpResult: MicrosoftHttpResult = await this.sendRequest(
      MS_DEVICE_CODE_ENDPOINT,
      http.RequestMethod.POST,
      headers,
      formBody
    );
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `请求设备代码网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_NETWORK_ERROR',
        `请求 Microsoft 设备代码失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      const oauthError: MsOAuthErrorInfo =
        MicrosoftAuthService.parseOAuthError(httpResult.body, httpResult.status);
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `请求设备代码失败 (HTTP ${httpResult.status}): ${oauthError.code} ${oauthError.description}`
      );
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_DEVICE_CODE_FAILED',
        `请求 Microsoft 设备代码失败: ${oauthError.description}`,
        oauthError.code
      );
    }

    let parsed: MsDeviceCodeResponse;
    try {
      parsed = JSON.parse(httpResult.body) as MsDeviceCodeResponse;
    } catch (error) {
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_INVALID_RESPONSE',
        'Microsoft 设备代码响应不是有效 JSON',
        MicrosoftAuthService.describeError(error as Object)
      );
    }
    if (parsed === undefined || parsed === null) {
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_INVALID_RESPONSE',
        'Microsoft 设备代码响应为空'
      );
    }
    const userCode: string = parsed.user_code !== undefined ? parsed.user_code : '';
    const deviceCode: string = parsed.device_code !== undefined ? parsed.device_code : '';
    if (userCode.length === 0 || deviceCode.length === 0) {
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_INVALID_RESPONSE',
        'Microsoft 设备代码响应缺少 user_code 或 device_code'
      );
    }
    const verificationUri: string =
      parsed.verification_uri !== undefined && parsed.verification_uri.length > 0
        ? parsed.verification_uri
        : 'https://microsoft.com/devicelogin';
    const message: string =
      parsed.message !== undefined && parsed.message.length > 0
        ? parsed.message
        : `请在浏览器中打开 ${verificationUri} 并输入代码 ${userCode} 以登录 Microsoft 账户`;
    let expiresInSeconds: number = DEFAULT_DEVICE_CODE_TTL_SECONDS;
    if (parsed.expires_in !== undefined && parsed.expires_in > 0) {
      expiresInSeconds = Math.floor(parsed.expires_in);
    }
    let intervalSeconds: number = DEFAULT_POLL_INTERVAL_SECONDS;
    if (parsed.interval !== undefined && parsed.interval >= 0) {
      intervalSeconds = Math.floor(parsed.interval);
    }
    const challenge: DeviceCodeChallenge = {
      userCode: userCode,
      deviceCode: deviceCode,
      verificationUri: verificationUri,
      expiresInSeconds: expiresInSeconds,
      intervalSeconds: intervalSeconds,
      message: message
    };
    return ResultFactory.success<DeviceCodeChallenge>(challenge);
  }

  public async pollDeviceCodeAndLogin(
    challenge: DeviceCodeChallenge,
    onStatus?: StatusListener
  ): Promise<CoreResult<AccountProfile>> {
    if (this.clientId.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_CLIENT_ID_MISSING',
        '未配置 Microsoft Azure 应用 ClientId，请通过 setClientId() 或构造函数配置'
      );
    }
    if (challenge.deviceCode.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_INVALID_CHALLENGE',
        '设备代码为空，请重新获取 Microsoft 设备代码'
      );
    }
    const ttlSeconds: number = challenge.expiresInSeconds > 0
      ? challenge.expiresInSeconds
      : DEFAULT_DEVICE_CODE_TTL_SECONDS;
    const deadlineMs: number = Date.now() + ttlSeconds * 1000;
    let intervalSeconds: number = challenge.intervalSeconds >= 0
      ? challenge.intervalSeconds
      : DEFAULT_POLL_INTERVAL_SECONDS;
    this.notifyStatus(onStatus, '正在等待用户在浏览器中完成 Microsoft 授权...');

    let firstPoll: boolean = true;
    let pollCount: number = 0;
    let tokenResponse: MsTokenResponse | undefined = undefined;
    while (true) {
      if (pollCount >= MAX_POLL_ITERATIONS) {
        return ResultFactory.failure<AccountProfile>(
          'MS_DEVICE_CODE_EXPIRED',
          '设备代码轮询次数过多，请重新获取设备代码'
        );
      }
      if (!firstPoll) {
        if (Date.now() >= deadlineMs) {
          return ResultFactory.failure<AccountProfile>(
            'MS_DEVICE_CODE_EXPIRED',
            '设备代码已过期，请重新获取设备代码'
          );
        }
        if (intervalSeconds > 0) {
          await this.sleep(intervalSeconds * 1000);
        }
        if (Date.now() >= deadlineMs) {
          return ResultFactory.failure<AccountProfile>(
            'MS_DEVICE_CODE_EXPIRED',
            '设备代码已过期，请重新获取设备代码'
          );
        }
      }
      firstPoll = false;
      pollCount += 1;

      const formBody: string =
        'grant_type=' + encodeURIComponent(DEVICE_CODE_GRANT_TYPE) +
        '&client_id=' + encodeURIComponent(this.clientId) +
        '&device_code=' + encodeURIComponent(challenge.deviceCode);
      const httpResult: MicrosoftHttpResult = await this.sendRequest(
        MS_TOKEN_ENDPOINT,
        http.RequestMethod.POST,
        MicrosoftAuthService.formHeaders(),
        formBody
      );
      if (!httpResult.completed) {
        HmclLogger.getInstance().warn(
          'MicrosoftAuthService',
          `轮询 Microsoft 令牌网络失败: ${httpResult.errorMessage}`
        );
        return ResultFactory.failure<AccountProfile>(
          'MS_NETWORK_ERROR',
          `轮询 Microsoft 授权状态失败: ${httpResult.errorMessage}`
        );
      }
      if (httpResult.status >= 200 && httpResult.status < 300) {
        const tokenResult: CoreResult<MsTokenResponse> =
          MicrosoftAuthService.parseTokenResponse(httpResult.body);
        if (!tokenResult.ok || tokenResult.data === undefined) {
          return MicrosoftAuthService.propagateFailure<AccountProfile>(
            tokenResult,
            'MS_INVALID_RESPONSE',
            'Microsoft 令牌响应无效'
          );
        }
        tokenResponse = tokenResult.data;
        break;
      }

      const oauthError: MsOAuthErrorInfo =
        MicrosoftAuthService.parseOAuthError(httpResult.body, httpResult.status);
      if (oauthError.code === 'authorization_pending') {
        continue;
      }
      if (oauthError.code === 'slow_down') {
        intervalSeconds = intervalSeconds + 5;
        this.notifyStatus(onStatus, 'Microsoft 授权服务要求降低轮询频率，正在继续等待授权...');
        continue;
      }
      if (oauthError.code === 'expired_token') {
        return ResultFactory.failure<AccountProfile>(
          'MS_DEVICE_CODE_EXPIRED',
          '设备代码已过期，请重新获取设备代码后重试',
          oauthError.description
        );
      }
      if (oauthError.code === 'access_denied' || oauthError.code === 'authorization_declined') {
        return ResultFactory.failure<AccountProfile>(
          'MS_ACCESS_DENIED',
          '用户拒绝了 Microsoft 账户授权，登录已取消',
          oauthError.description
        );
      }
      if (oauthError.code === 'bad_verification_code') {
        return ResultFactory.failure<AccountProfile>(
          'MS_BAD_VERIFICATION_CODE',
          '设备代码无效或已过期，请重新获取设备代码',
          oauthError.description
        );
      }
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `Microsoft 令牌轮询失败 (HTTP ${httpResult.status}): ${oauthError.code} ${oauthError.description}`
      );
      return ResultFactory.failure<AccountProfile>(
        'MS_TOKEN_POLL_FAILED',
        `Microsoft 授权失败: ${oauthError.description}`,
        oauthError.code
      );
    }

    if (tokenResponse === undefined || tokenResponse.access_token === undefined) {
      return ResultFactory.failure<AccountProfile>(
        'MS_INVALID_RESPONSE',
        'Microsoft 令牌响应无效'
      );
    }
    const msAccessToken: string = tokenResponse.access_token;
    const msRefreshToken: string =
      tokenResponse.refresh_token !== undefined ? tokenResponse.refresh_token : '';
    const msExpiresIn: number =
      tokenResponse.expires_in !== undefined && tokenResponse.expires_in > 0
        ? tokenResponse.expires_in
        : 3600;

    const sessionResult: CoreResult<MinecraftSession> =
      await this.performXboxMinecraftLogin(msAccessToken, msExpiresIn, onStatus);
    if (!sessionResult.ok || sessionResult.data === undefined) {
      return MicrosoftAuthService.propagateFailure<AccountProfile>(
        sessionResult,
        'MS_LOGIN_FAILED',
        'Microsoft 登录失败'
      );
    }
    const profile: AccountProfile = this.buildAccountProfile(
      sessionResult.data,
      msRefreshToken,
      undefined,
      MS_AUTH_MODE_AZURE_DEVICE_CODE
    );
    this.notifyStatus(onStatus, `Microsoft 登录成功，欢迎 ${profile.username}`);
    HmclLogger.getInstance().info(
      'MicrosoftAuthService',
      `Microsoft 登录成功: ${profile.username}`
    );
    return ResultFactory.success<AccountProfile>(profile);
  }

  public async refreshAccount(account: AccountProfile): Promise<CoreResult<AccountProfile>> {
    if (account.type !== AccountType.MICROSOFT) {
      return ResultFactory.failure<AccountProfile>(
        'MS_INVALID_ACCOUNT_TYPE',
        '仅 Microsoft 正版账号支持刷新登录状态'
      );
    }
    const isLiveMode: boolean = account.msAuthMode === MS_AUTH_MODE_LIVE_WEBVIEW;
    if (!isLiveMode && this.clientId.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_CLIENT_ID_MISSING',
        '未配置 Microsoft Azure 应用 ClientId，请通过 setClientId() 或构造函数配置'
      );
    }
    const oldRefreshToken: string =
      account.refreshToken !== undefined ? account.refreshToken : '';
    if (oldRefreshToken.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_REFRESH_TOKEN_MISSING',
        'Microsoft 账号缺少 refreshToken，请重新登录'
      );
    }

    const tokenEndpoint: string = isLiveMode ? MS_LIVE_TOKEN_ENDPOINT : MS_TOKEN_ENDPOINT;
    const formBody: string = isLiveMode
      ? ('grant_type=refresh_token' +
        '&client_id=' + encodeURIComponent(MS_LIVE_CLIENT_ID) +
        '&refresh_token=' + encodeURIComponent(oldRefreshToken) +
        '&scope=' + encodeURIComponent(MS_LIVE_SCOPE) +
        '&redirect_uri=' + encodeURIComponent(MS_LIVE_REDIRECT_URI))
      : ('grant_type=refresh_token' +
        '&client_id=' + encodeURIComponent(this.clientId) +
        '&refresh_token=' + encodeURIComponent(oldRefreshToken) +
        '&scope=' + encodeURIComponent(MS_SCOPE));
    const httpResult: MicrosoftHttpResult = await this.sendRequest(
      tokenEndpoint,
      http.RequestMethod.POST,
      MicrosoftAuthService.formHeaders(),
      formBody
    );
    if (!httpResult.completed) {
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `刷新 Microsoft 令牌网络失败: ${httpResult.errorMessage}`
      );
      return ResultFactory.failure<AccountProfile>(
        'MS_NETWORK_ERROR',
        `刷新 Microsoft 令牌失败: ${httpResult.errorMessage}`
      );
    }
    if (httpResult.status < 200 || httpResult.status >= 300) {
      const oauthError: MsOAuthErrorInfo =
        MicrosoftAuthService.parseOAuthError(httpResult.body, httpResult.status);
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `刷新 Microsoft 令牌失败 (HTTP ${httpResult.status}): ${oauthError.code} ${oauthError.description}`
      );
      if (oauthError.code === 'invalid_grant' || oauthError.code === 'interaction_required') {
        return ResultFactory.failure<AccountProfile>(
          'MS_REFRESH_FAILED',
          'Microsoft 刷新令牌已失效或已被撤销，请重新登录。',
          oauthError.description
        );
      }
      return ResultFactory.failure<AccountProfile>(
        'MS_REFRESH_FAILED',
        `刷新 Microsoft 令牌失败: ${oauthError.description}`,
        oauthError.code
      );
    }

    const tokenResult: CoreResult<MsTokenResponse> =
      MicrosoftAuthService.parseTokenResponse(httpResult.body);
    if (!tokenResult.ok || tokenResult.data === undefined) {
      return MicrosoftAuthService.propagateFailure<AccountProfile>(
        tokenResult,
        'MS_INVALID_RESPONSE',
        'Microsoft 刷新令牌响应无效'
      );
    }
    const tokenData: MsTokenResponse = tokenResult.data;
    if (tokenData.access_token === undefined || tokenData.access_token.length === 0) {
      return ResultFactory.failure<AccountProfile>(
        'MS_INVALID_RESPONSE',
        'Microsoft 刷新令牌响应缺少 access_token'
      );
    }
    const newRefreshToken: string =
      tokenData.refresh_token !== undefined && tokenData.refresh_token.length > 0
        ? tokenData.refresh_token
        : oldRefreshToken;
    const msExpiresIn: number =
      tokenData.expires_in !== undefined && tokenData.expires_in > 0
        ? tokenData.expires_in
        : 3600;

    const sessionResult: CoreResult<MinecraftSession> =
      await this.performXboxMinecraftLogin(
        tokenData.access_token,
        msExpiresIn,
        undefined,
        !isLiveMode
      );
    if (!sessionResult.ok || sessionResult.data === undefined) {
      return MicrosoftAuthService.propagateFailure<AccountProfile>(
        sessionResult,
        'MS_REFRESH_FAILED',
        '刷新 Microsoft 账号登录状态失败'
      );
    }
    const updated: AccountProfile = this.buildAccountProfile(
      sessionResult.data,
      newRefreshToken,
      account,
      isLiveMode ? MS_AUTH_MODE_LIVE_WEBVIEW : MS_AUTH_MODE_AZURE_DEVICE_CODE
    );
    HmclLogger.getInstance().info(
      'MicrosoftAuthService',
      `Microsoft 账号令牌已刷新: ${updated.username}`
    );
    return ResultFactory.success<AccountProfile>(updated);
  }

  // ---------------------------------------------------------------------------
  // Xbox Live -> XSTS -> Minecraft chain
  // ---------------------------------------------------------------------------

  private async performXboxMinecraftLogin(
    msAccessToken: string,
    msExpiresInSeconds: number,
    onStatus?: StatusListener,
    useRpsPrefix: boolean = true
  ): Promise<CoreResult<MinecraftSession>> {
    if (msAccessToken.length === 0) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_TOKEN',
        'Microsoft 访问令牌为空'
      );
    }

    // 1. Xbox Live authentication.
    this.notifyStatus(onStatus, '正在通过 Xbox Live 验证 Microsoft 账户...');
    const xblProperties: XboxAuthProperties = {
      AuthMethod: 'RPS',
      SiteName: 'user.auth.xboxlive.com',
      RpsTicket: useRpsPrefix ? ('d=' + msAccessToken) : msAccessToken
    };
    const xblRequest: XboxAuthRequest = {
      Properties: xblProperties,
      RelyingParty: 'http://auth.xboxlive.com',
      TokenType: 'JWT'
    };
    const xblHeaders: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'x-xbl-contract-version': '0',
      'User-Agent': USER_AGENT
    };
    const xblHttp: MicrosoftHttpResult = await this.sendRequest(
      XBOX_LIVE_AUTH_ENDPOINT,
      http.RequestMethod.POST,
      xblHeaders,
      JSON.stringify(xblRequest)
    );
    if (!xblHttp.completed) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_NETWORK_ERROR',
        `Xbox Live 登录网络失败: ${xblHttp.errorMessage}`
      );
    }
    if (xblHttp.status < 200 || xblHttp.status >= 300) {
      const detail: string =
        MicrosoftAuthService.extractServiceMessage(xblHttp.body, xblHttp.status);
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `Xbox Live 登录失败 (HTTP ${xblHttp.status}): ${detail}`
      );
      return ResultFactory.failure<MinecraftSession>(
        'MS_XBL_AUTH_FAILED',
        `Xbox Live 登录失败 (HTTP ${xblHttp.status}): ${detail}`
      );
    }
    let xblParsed: XboxAuthResponse;
    try {
      xblParsed = JSON.parse(xblHttp.body) as XboxAuthResponse;
    } catch (error) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_RESPONSE',
        'Xbox Live 登录响应不是有效 JSON',
        MicrosoftAuthService.describeError(error as Object)
      );
    }
    if (xblParsed === undefined || xblParsed === null) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_XBL_AUTH_FAILED',
        'Xbox Live 登录响应为空'
      );
    }
    const xblToken: string = xblParsed.Token !== undefined ? xblParsed.Token : '';
    if (xblToken.length === 0) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_XBL_AUTH_FAILED',
        'Xbox Live 登录响应缺少 Token'
      );
    }
    const xblUhs: string = MicrosoftAuthService.extractUhs(xblParsed);
    if (xblUhs.length === 0) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_XBL_AUTH_FAILED',
        'Xbox Live 登录响应缺少用户哈希 (uhs)'
      );
    }

    // 2. XSTS authorization.
    this.notifyStatus(onStatus, '正在通过 Xbox XSTS 服务授权...');
    const xstsProperties: XstsProperties = {
      SandboxId: 'RETAIL',
      UserTokens: [xblToken]
    };
    const xstsRequest: XstsRequest = {
      Properties: xstsProperties,
      RelyingParty: 'rp://api.minecraftservices.com/',
      TokenType: 'JWT'
    };
    const xstsHeaders: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'x-xbl-contract-version': '1',
      'User-Agent': USER_AGENT
    };
    const xstsHttp: MicrosoftHttpResult = await this.sendRequest(
      XSTS_AUTH_ENDPOINT,
      http.RequestMethod.POST,
      xstsHeaders,
      JSON.stringify(xstsRequest)
    );
    if (!xstsHttp.completed) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_NETWORK_ERROR',
        `Xbox XSTS 授权网络失败: ${xstsHttp.errorMessage}`
      );
    }
    if (xstsHttp.status < 200 || xstsHttp.status >= 300) {
      const xstsError: XstsErrorDetail =
        MicrosoftAuthService.parseXstsError(xstsHttp.body);
      if (xstsError.hasXErr) {
        const description: XstsErrorDescription =
          MicrosoftAuthService.describeXstsError(xstsError.xerr);
        HmclLogger.getInstance().warn(
          'MicrosoftAuthService',
          `XSTS 授权失败 XErr=${xstsError.xerr}: ${xstsError.message}`
        );
        return ResultFactory.failure<MinecraftSession>(
          description.code,
          description.message,
          `XErr=${xstsError.xerr}` +
            (xstsError.message.length > 0 ? ` ${xstsError.message}` : '')
        );
      }
      const xstsMessage: string = xstsError.message.length > 0
        ? xstsError.message
        : `HTTP ${xstsHttp.status}`;
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `XSTS 授权失败 (HTTP ${xstsHttp.status}): ${xstsMessage}`
      );
      return ResultFactory.failure<MinecraftSession>(
        'MS_XSTS_FAILED',
        `Xbox XSTS 授权失败 (HTTP ${xstsHttp.status}): ${xstsMessage}`,
        xstsError.redirect.length > 0 ? xstsError.redirect : undefined
      );
    }
    let xstsParsed: XboxAuthResponse;
    try {
      xstsParsed = JSON.parse(xstsHttp.body) as XboxAuthResponse;
    } catch (error) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_RESPONSE',
        'Xbox XSTS 授权响应不是有效 JSON',
        MicrosoftAuthService.describeError(error as Object)
      );
    }
    if (xstsParsed === undefined || xstsParsed === null) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_XSTS_FAILED',
        'Xbox XSTS 授权响应为空'
      );
    }
    const xstsToken: string = xstsParsed.Token !== undefined ? xstsParsed.Token : '';
    if (xstsToken.length === 0) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_XSTS_FAILED',
        'Xbox XSTS 授权响应缺少 Token'
      );
    }
    const xstsUhs: string = MicrosoftAuthService.extractUhs(xstsParsed);
    const effectiveUhs: string = xstsUhs.length > 0 ? xstsUhs : xblUhs;

    // 3. Minecraft login_with_xbox.
    this.notifyStatus(onStatus, '正在登录 Minecraft 正版服务...');
    const mcLoginRequest: MinecraftXboxLoginRequest = {
      identityToken: 'XBL3.0 x=' + effectiveUhs + ';' + xstsToken
    };
    const mcHeaders: Record<string, string> = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'User-Agent': USER_AGENT
    };
    const mcHttp: MicrosoftHttpResult = await this.sendRequest(
      MINECRAFT_XBOX_LOGIN_ENDPOINT,
      http.RequestMethod.POST,
      mcHeaders,
      JSON.stringify(mcLoginRequest)
    );
    if (!mcHttp.completed) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_NETWORK_ERROR',
        `Minecraft 登录网络失败: ${mcHttp.errorMessage}`
      );
    }
    if (mcHttp.status < 200 || mcHttp.status >= 300) {
      const detail: string =
        MicrosoftAuthService.extractServiceMessage(mcHttp.body, mcHttp.status);
      HmclLogger.getInstance().warn(
        'MicrosoftAuthService',
        `Minecraft 登录失败 (HTTP ${mcHttp.status}): ${detail}`
      );
      return ResultFactory.failure<MinecraftSession>(
        'MS_MINECRAFT_LOGIN_FAILED',
        `Minecraft 登录失败 (HTTP ${mcHttp.status}): ${detail}`
      );
    }
    let mcParsed: MinecraftLoginResponse;
    try {
      mcParsed = JSON.parse(mcHttp.body) as MinecraftLoginResponse;
    } catch (error) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_RESPONSE',
        'Minecraft 登录响应不是有效 JSON',
        MicrosoftAuthService.describeError(error as Object)
      );
    }
    if (mcParsed === undefined || mcParsed === null) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_MINECRAFT_LOGIN_FAILED',
        'Minecraft 登录响应为空'
      );
    }
    const mcAccessToken: string =
      mcParsed.access_token !== undefined && mcParsed.access_token.length > 0
        ? mcParsed.access_token
        : (mcParsed.accessToken !== undefined ? mcParsed.accessToken : '');
    if (mcAccessToken.length === 0) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_MINECRAFT_LOGIN_FAILED',
        'Minecraft 登录响应缺少 accessToken'
      );
    }
    let mcExpiresInSeconds: number = DEFAULT_MINECRAFT_TOKEN_TTL_SECONDS;
    if (mcParsed.expires_in !== undefined && mcParsed.expires_in > 0) {
      mcExpiresInSeconds = Math.floor(mcParsed.expires_in);
    } else if (msExpiresInSeconds > 0) {
      mcExpiresInSeconds = Math.floor(msExpiresInSeconds);
    }

    // 4. Minecraft profile (skin / cape URLs).
    this.notifyStatus(onStatus, '正在获取 Minecraft 正版档案...');
    const profileHeaders: Record<string, string> = {
      'Authorization': 'Bearer ' + mcAccessToken,
      'Accept': 'application/json',
      'User-Agent': USER_AGENT
    };
    const profileHttp: MicrosoftHttpResult = await this.sendRequest(
      MINECRAFT_PROFILE_ENDPOINT,
      http.RequestMethod.GET,
      profileHeaders,
      ''
    );
    if (!profileHttp.completed) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_NETWORK_ERROR',
        `获取 Minecraft 档案网络失败: ${profileHttp.errorMessage}`
      );
    }
    if (profileHttp.status === 404) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_NO_MINECRAFT_PROFILE',
        '该 Microsoft 账户未购买正版 Minecraft（找不到游戏档案）。请确认此账户已购买并创建角色。'
      );
    }
    if (profileHttp.status === 401) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_MINECRAFT_AUTH_FAILED',
        'Minecraft 访问令牌无效或已过期，请重新登录 Microsoft 账户。'
      );
    }
    if (profileHttp.status < 200 || profileHttp.status >= 300) {
      const detail: string =
        MicrosoftAuthService.extractServiceMessage(profileHttp.body, profileHttp.status);
      return ResultFactory.failure<MinecraftSession>(
        'MS_PROFILE_FETCH_FAILED',
        `获取 Minecraft 正版档案失败 (HTTP ${profileHttp.status}): ${detail}`
      );
    }
    let profileParsed: MinecraftProfileResponse;
    try {
      profileParsed = JSON.parse(profileHttp.body) as MinecraftProfileResponse;
    } catch (error) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_RESPONSE',
        'Minecraft 档案响应不是有效 JSON',
        MicrosoftAuthService.describeError(error as Object)
      );
    }
    if (profileParsed === undefined || profileParsed === null) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_PROFILE',
        'Minecraft 档案响应为空'
      );
    }
    const profileIdRaw: string =
      profileParsed.id !== undefined ? profileParsed.id : '';
    const profileName: string =
      profileParsed.name !== undefined ? profileParsed.name : '';
    const profileId: string = MicrosoftAuthService.normalizeMinecraftUuid(profileIdRaw);
    if (profileId.length === 0 || profileName.length === 0) {
      return ResultFactory.failure<MinecraftSession>(
        'MS_INVALID_PROFILE',
        'Minecraft 档案响应缺少角色 id 或 name'
      );
    }
    const skinUrl: string =
      MicrosoftAuthService.findActiveTextureUrl(profileParsed.skins);
    const capeUrl: string =
      MicrosoftAuthService.findActiveTextureUrl(profileParsed.capes);
    const session: MinecraftSession = {
      accessToken: mcAccessToken,
      expiresInSeconds: mcExpiresInSeconds,
      profileId: profileId,
      profileName: profileName,
      skinUrl: skinUrl,
      capeUrl: capeUrl
    };
    return ResultFactory.success<MinecraftSession>(session);
  }

  // ---------------------------------------------------------------------------
  // HTTP
  // ---------------------------------------------------------------------------

  private async sendRequest(
    url: string,
    method: http.RequestMethod,
    headers: Record<string, string>,
    body: string
  ): Promise<MicrosoftHttpResult> {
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
        errorMessage: MicrosoftAuthService.describeError(error as Object)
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

  private static formHeaders(): Record<string, string> {
    const headers: Record<string, string> = {
      'Content-Type': 'application/x-www-form-urlencoded',
      'Accept': 'application/json',
      'User-Agent': USER_AGENT
    };
    return headers;
  }

  private sleep(delayMs: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout((): void => {
        resolve();
      }, delayMs);
    });
  }

  private notifyStatus(listener: StatusListener | undefined, text: string): void {
    if (listener === undefined) {
      return;
    }
    try {
      listener(text);
    } catch (error) {
      // Status callback failures must not abort the login flow.
    }
  }

  // ---------------------------------------------------------------------------
  // Parsing helpers
  // ---------------------------------------------------------------------------

  private static parseTokenResponse(body: string): CoreResult<MsTokenResponse> {
    let parsed: MsTokenResponse;
    try {
      parsed = JSON.parse(body) as MsTokenResponse;
    } catch (error) {
      return ResultFactory.failure<MsTokenResponse>(
        'MS_INVALID_RESPONSE',
        'Microsoft 令牌响应不是有效 JSON',
        MicrosoftAuthService.describeError(error as Object)
      );
    }
    if (parsed === undefined || parsed === null) {
      return ResultFactory.failure<MsTokenResponse>(
        'MS_INVALID_RESPONSE',
        'Microsoft 令牌响应为空'
      );
    }
    if (parsed.access_token === undefined || parsed.access_token.length === 0) {
      return ResultFactory.failure<MsTokenResponse>(
        'MS_INVALID_RESPONSE',
        'Microsoft 令牌响应缺少 access_token'
      );
    }
    return ResultFactory.success<MsTokenResponse>(parsed);
  }

  private static parseOAuthError(body: string, status: number): MsOAuthErrorInfo {
    let code: string = '';
    let description: string = '';
    try {
      const parsed: MsOAuthErrorResponse = JSON.parse(body) as MsOAuthErrorResponse;
      if (parsed !== undefined && parsed !== null) {
        if (parsed.error !== undefined) {
          code = parsed.error;
        }
        if (parsed.error_description !== undefined &&
          parsed.error_description.length > 0) {
          description = parsed.error_description;
        }
      }
    } catch (error) {
      // Non-JSON error body: use HTTP status.
    }
    if (code.length === 0) {
      code = 'http_' + status.toString();
    }
    if (description.length === 0) {
      description = `HTTP ${status}`;
    }
    const info: MsOAuthErrorInfo = {
      code: code,
      description: description
    };
    return info;
  }

  private static parseXstsError(body: string): XstsErrorDetail {
    const detail: XstsErrorDetail = {
      hasXErr: false,
      xerr: 0,
      message: '',
      redirect: ''
    };
    try {
      const parsed: ServiceErrorResponse = JSON.parse(body) as ServiceErrorResponse;
      if (parsed !== undefined && parsed !== null) {
        if (typeof parsed.XErr === 'number') {
          detail.hasXErr = true;
          detail.xerr = parsed.XErr;
        }
        if (parsed.Message !== undefined && parsed.Message.length > 0) {
          detail.message = parsed.Message;
        }
        if (parsed.Redirect !== undefined && parsed.Redirect.length > 0) {
          detail.redirect = parsed.Redirect;
        }
      }
    } catch (error) {
      // Non-JSON XSTS error body.
    }
    return detail;
  }

  private static describeXstsError(xerr: number): XstsErrorDescription {
    if (xerr === 2148916233) {
      const result: XstsErrorDescription = {
        code: 'MS_XBOX_ACCOUNT_MISSING',
        message: '该 Microsoft 账户尚未创建 Xbox 档案（未注册 Xbox Live）。请先登录 xbox.com 或 Xbox App 创建档案后重试。'
      };
      return result;
    }
    if (xerr === 2148916235) {
      const result: XstsErrorDescription = {
        code: 'MS_XBOX_REGION_UNSUPPORTED',
        message: '该 Microsoft 账户所在国家/地区暂不支持 Xbox Live，无法登录 Minecraft 正版服务。'
      };
      return result;
    }
    if (xerr === 2148916236 || xerr === 2148916237) {
      const result: XstsErrorDescription = {
        code: 'MS_XBOX_ADULT_VERIFICATION_REQUIRED',
        message: '该 Microsoft 账户需要进行成人身份验证（韩国地区要求），请先完成 Xbox 成人验证后重试。'
      };
      return result;
    }
    if (xerr === 2148916238) {
      const result: XstsErrorDescription = {
        code: 'MS_XBOX_CHILD_ACCOUNT',
        message: '该 Microsoft 账户为未成年人账户，需由成年人将其添加到 Microsoft 家庭组并授予权限后才能登录 Xbox Live / Minecraft。'
      };
      return result;
    }
    const fallback: XstsErrorDescription = {
      code: 'MS_XSTS_FAILED',
      message: `Xbox XSTS 授权失败 (XErr ${xerr})，请检查 Microsoft 账户的 Xbox 档案状态后重试。`
    };
    return fallback;
  }

  private static extractUhs(response: XboxAuthResponse): string {
    if (response.DisplayClaims === undefined || response.DisplayClaims === null) {
      return '';
    }
    const claims: XboxDisplayClaim[] | undefined = response.DisplayClaims.xui;
    if (claims === undefined || !Array.isArray(claims) || claims.length === 0) {
      return '';
    }
    const first: XboxDisplayClaim = claims[0];
    if (first === undefined || first === null) {
      return '';
    }
    return first.uhs !== undefined ? first.uhs : '';
  }

  private static findActiveTextureUrl(textures: MinecraftProfileTexture[] | undefined): string {
    if (textures === undefined || !Array.isArray(textures)) {
      return '';
    }
    for (const texture of textures) {
      if (texture === undefined || texture === null) {
        continue;
      }
      const state: string = texture.state !== undefined
        ? texture.state.toUpperCase()
        : '';
      const url: string = texture.url !== undefined ? texture.url : '';
      if (state === 'ACTIVE' && url.length > 0) {
        if (url.startsWith('http://textures.minecraft.net/')) {
          return 'https://' + url.substring('http://'.length);
        }
        return url;
      }
    }
    return '';
  }

  private static normalizeMinecraftUuid(rawId: string): string {
    return rawId.trim().split('-').join('').toLowerCase();
  }

  private static extractServiceMessage(body: string, status: number): string {
    try {
      const parsed: ServiceErrorResponse = JSON.parse(body) as ServiceErrorResponse;
      if (parsed !== undefined && parsed !== null) {
        if (parsed.Message !== undefined && parsed.Message.length > 0) {
          return parsed.Message;
        }
        if (parsed.errorMessage !== undefined && parsed.errorMessage.length > 0) {
          return parsed.errorMessage;
        }
        if (parsed.error_description !== undefined &&
          parsed.error_description.length > 0) {
          return parsed.error_description;
        }
        if (parsed.error !== undefined && parsed.error.length > 0) {
          return parsed.error;
        }
      }
    } catch (error) {
      // Non-JSON body.
    }
    return `HTTP ${status}`;
  }

  private static propagateFailure<T>(
    source: FailureCarrier,
    fallbackCode: string,
    fallbackMessage: string
  ): CoreResult<T> {
    const error: CoreError | undefined = source.error;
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
    if (typeof be.code === 'number' && typeof be.message === 'string' && be.message.length > 0) {
      return `[${be.code}] ${be.message}`;
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }

  private buildAccountProfile(
    session: MinecraftSession,
    refreshToken: string,
    existing: AccountProfile | undefined,
    msAuthMode?: string
  ): AccountProfile {
    const now: number = Date.now();
    const id: string = existing !== undefined && existing.id.length > 0
      ? existing.id
      : 'microsoft-' + session.profileId;
    const createdAt: number = existing !== undefined && existing.createdAt > 0
      ? existing.createdAt
      : now;
    const selected: boolean = existing !== undefined ? existing.selected === true : false;
    const expiresInSeconds: number = session.expiresInSeconds > 0
      ? session.expiresInSeconds
      : DEFAULT_MINECRAFT_TOKEN_TTL_SECONDS;
    const expiresAt: number = now + Math.floor(expiresInSeconds) * 1000;
    const profile: AccountProfile = {
      id: id,
      type: AccountType.MICROSOFT,
      username: session.profileName,
      uuid: session.profileId,
      accessToken: session.accessToken,
      tokenExpiresAt: expiresAt,
      selected: selected,
      createdAt: createdAt,
      updatedAt: now
    };
    if (msAuthMode !== undefined && msAuthMode.length > 0) {
      profile.msAuthMode = msAuthMode;
    } else if (existing !== undefined && existing.msAuthMode !== undefined) {
      profile.msAuthMode = existing.msAuthMode;
    }
    if (refreshToken.length > 0) {
      profile.refreshToken = refreshToken;
    }
    if (session.skinUrl.length > 0) {
      profile.skinUrl = session.skinUrl;
    }
    if (session.capeUrl.length > 0) {
      profile.capeUrl = session.capeUrl;
    }
    return profile;
  }
}
