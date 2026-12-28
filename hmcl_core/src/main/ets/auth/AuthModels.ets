import { CoreResult } from '../common/CoreTypes';

export enum AccountType {
  OFFLINE = 'offline',
  MICROSOFT = 'microsoft',
  AUTHLIB_INJECTOR = 'authlib_injector'
}

export interface AccountProfile {
  id: string;                 // Unique account entry ID in launcher storage
  type: AccountType;
  username: string;           // In-game player name
  uuid: string;               // 32-char hex UUID (no dashes) or canonical dashed UUID
  accessToken: string;        // '0' for offline accounts
  refreshToken?: string;      // Microsoft OAuth refresh token
  tokenExpiresAt?: number;    // Epoch ms
  msAuthMode?: string;        // 'live_webview' | 'azure_device_code'
  authServerUrl?: string;     // Only for AUTHLIB_INJECTOR
  skinUrl?: string;
  capeUrl?: string;
  selected: boolean;
  createdAt: number;
  updatedAt: number;
}

export interface DeviceCodeChallenge {
  userCode: string;
  deviceCode: string;
  verificationUri: string;
  expiresInSeconds: number;
  intervalSeconds: number;
  message: string;
}

export interface AuthlibServerMeta {
  apiRoot: string;
  serverName: string;
  implementationName: string;
  implementationVersion: string;
  skinDomains: string[];
  signaturePublicKey: string;
}

export interface IAuthRepository {
  listAccounts(): Promise<AccountProfile[]>;
  saveAccount(account: AccountProfile): Promise<void>;
  deleteAccount(accountId: string): Promise<void>;
  setSelectedAccount(accountId: string): Promise<void>;
  getSelectedAccount(): Promise<AccountProfile | undefined>;
}

export interface IOfflineAuthService {
  createOfflineAccount(username: string, customUuid?: string): CoreResult<AccountProfile>;
  computeOfflineUuid(username: string): string;
}

export interface IMicrosoftAuthService {
  getLiveAuthorizeUrl(): string;
  loginWithLiveAuthCode(
    authCode: string,
    onStatus?: (stageText: string) => void
  ): Promise<CoreResult<AccountProfile>>;
  requestDeviceCode(): Promise<CoreResult<DeviceCodeChallenge>>;
  pollDeviceCodeAndLogin(
    challenge: DeviceCodeChallenge,
    onStatus?: (stageText: string) => void
  ): Promise<CoreResult<AccountProfile>>;
  refreshAccount(account: AccountProfile): Promise<CoreResult<AccountProfile>>;
}

export interface IAuthlibInjectorService {
  fetchServerMeta(rawApiUrl: string): Promise<CoreResult<AuthlibServerMeta>>;
  loginWithPassword(
    apiRoot: string,
    emailOrUsername: string,
    password: string
  ): Promise<CoreResult<AccountProfile[]>>;
  refreshToken(account: AccountProfile): Promise<CoreResult<AccountProfile>>;
}
