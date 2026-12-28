import { CoreResult, ResultFactory } from '../common/CoreTypes';
import { PureHashUtils } from '../common/HashUtils';
import { AccountProfile, AccountType, IOfflineAuthService } from './AuthModels';

const OFFLINE_PLAYER_PREFIX: string = 'OfflinePlayer:';
const MIN_USERNAME_LENGTH: number = 1;
const MAX_USERNAME_LENGTH: number = 16;
const UUID_COMPACT_LENGTH: number = 32;
const UUID_DASHED_LENGTH: number = 36;
const UUID_DASH_POSITIONS: number[] = [8, 13, 18, 23];

/**
 * Offline account service.
 *
 * Offline UUIDs follow Minecraft Java's
 * UUID.nameUUIDFromBytes(("OfflinePlayer:" + username).getBytes(UTF_8)):
 * MD5 digest with version bits set to 3 and RFC 4122 variant bits applied.
 * The returned UUID is always 32 lowercase hex characters without hyphens.
 */
export class OfflineAuthService implements IOfflineAuthService {
  public constructor() {
  }

  /**
   * Deterministically compute the Minecraft offline UUID for a username.
   * createOfflineAccount() performs username validation.
   */
  public computeOfflineUuid(username: string): string {
    const input: string = OFFLINE_PLAYER_PREFIX + username;
    const digest: Uint8Array = PureHashUtils.md5Bytes(PureHashUtils.utf8Encode(input));
    const bytes: Uint8Array = new Uint8Array(digest.byteLength);
    bytes.set(digest);
    // Version 3 (MD5 name-based UUID).
    bytes[6] = (bytes[6] & 0x0f) | 0x30;
    // RFC 4122 variant: most significant bits are 10xx.
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return PureHashUtils.bytesToHex(bytes);
  }

  /**
   * Create a new offline AccountProfile. customUuid may be a compact 32-char
   * hex string or a canonical dashed UUID (8-4-4-4-12).
   */
  public createOfflineAccount(username: string, customUuid?: string): CoreResult<AccountProfile> {
    const usernameError: string = OfflineAuthService.validateUsername(username);
    if (usernameError.length > 0) {
      return ResultFactory.failure<AccountProfile>('AUTH_INVALID_USERNAME', usernameError);
    }

    let uuid: string = '';
    if (customUuid !== undefined) {
      const normalized: string | undefined = OfflineAuthService.normalizeCustomUuid(customUuid);
      if (normalized === undefined) {
        return ResultFactory.failure<AccountProfile>(
          'AUTH_INVALID_CUSTOM_UUID',
          '自定义 UUID 必须为 32 位十六进制字符串（可带标准 8-4-4-4-12 连字符）'
        );
      }
      uuid = normalized;
    } else {
      uuid = this.computeOfflineUuid(username);
    }

    const now: number = Date.now();
    const profile: AccountProfile = {
      id: 'offline-' + uuid,
      type: AccountType.OFFLINE,
      username: username,
      uuid: uuid,
      accessToken: '0',
      selected: false,
      createdAt: now,
      updatedAt: now
    };
    return ResultFactory.success<AccountProfile>(profile);
  }

  private static validateUsername(username: string): string {
    if (username.length < MIN_USERNAME_LENGTH || username.length > MAX_USERNAME_LENGTH) {
      return `用户名长度必须为 ${MIN_USERNAME_LENGTH}~${MAX_USERNAME_LENGTH} 个字符`;
    }
    for (let i = 0; i < username.length; i++) {
      const code: number = username.charCodeAt(i);
      const isDigit: boolean = code >= 0x30 && code <= 0x39;
      const isUpperAscii: boolean = code >= 0x41 && code <= 0x5a;
      const isLowerAscii: boolean = code >= 0x61 && code <= 0x7a;
      const isUnderscore: boolean = code === 0x5f;
      const isCjkUnified: boolean = code >= 0x4e00 && code <= 0x9fff;
      const isCjkExtensionA: boolean = code >= 0x3400 && code <= 0x4dbf;
      if (!isDigit && !isUpperAscii && !isLowerAscii && !isUnderscore &&
        !isCjkUnified && !isCjkExtensionA) {
        return '用户名只能包含中文、英文字母、数字和下划线';
      }
    }
    return '';
  }

  /**
   * Accepts 32-char compact hex UUIDs and canonical dashed UUIDs, returning
   * 32 lowercase hex characters. Returns undefined for malformed input.
   */
  private static normalizeCustomUuid(rawUuid: string): string | undefined {
    const trimmed: string = rawUuid.trim();
    let compact: string = '';
    if (trimmed.length === UUID_COMPACT_LENGTH) {
      compact = trimmed;
    } else if (trimmed.length === UUID_DASHED_LENGTH) {
      for (const dashPosition of UUID_DASH_POSITIONS) {
        if (trimmed.charAt(dashPosition) !== '-') {
          return undefined;
        }
      }
      compact = trimmed.substring(0, 8) + trimmed.substring(9, 13) +
        trimmed.substring(14, 18) + trimmed.substring(19, 23) + trimmed.substring(24, 36);
    } else {
      return undefined;
    }
    if (compact.length !== UUID_COMPACT_LENGTH) {
      return undefined;
    }
    for (let i = 0; i < compact.length; i++) {
      const code: number = compact.charCodeAt(i);
      const isDigit: boolean = code >= 0x30 && code <= 0x39;
      const isUpperHex: boolean = code >= 0x41 && code <= 0x46;
      const isLowerHex: boolean = code >= 0x61 && code <= 0x66;
      if (!isDigit && !isUpperHex && !isLowerHex) {
        return undefined;
      }
    }
    return compact.toLowerCase();
  }
}
