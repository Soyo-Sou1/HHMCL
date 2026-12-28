import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CoreResult, ResultFactory } from './CoreTypes';

const HEX_DIGITS: string = '0123456789abcdef';
const HASH_READ_CHUNK_BYTES: number = 64 * 1024;

const MD5_SHIFTS: number[] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
];

const MD5_K: number[] = [
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
  0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
  0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
  0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
  0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
  0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
  0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
  0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
  0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
  0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
  0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
  0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
  0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
  0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
];

/**
 * Pure ArkTS MD5 (RFC 1321) incremental hasher. Used as a deterministic
 * fallback when CryptoArchitecture Kit is unavailable (for example in
 * non-device unit tests).
 */
class PureMd5Hasher {
  private stateA: number = 0x67452301;
  private stateB: number = 0xefcdab89;
  private stateC: number = 0x98badcfe;
  private stateD: number = 0x10325476;
  private readonly block: Uint8Array = new Uint8Array(64);
  private blockLen: number = 0;
  private totalBytes: number = 0;
  private finalized: boolean = false;

  public update(data: Uint8Array): void {
    if (this.finalized) {
      throw new Error('MD5 hasher already finalized');
    }
    this.totalBytes += data.byteLength;
    let offset: number = 0;
    while (offset < data.byteLength) {
      const need: number = 64 - this.blockLen;
      const available: number = data.byteLength - offset;
      const take: number = available < need ? available : need;
      for (let i = 0; i < take; i++) {
        this.block[this.blockLen + i] = data[offset + i];
      }
      this.blockLen += take;
      offset += take;
      if (this.blockLen === 64) {
        this.processBlock();
        this.blockLen = 0;
      }
    }
  }

  public digestBytes(): Uint8Array {
    if (this.finalized) {
      throw new Error('MD5 hasher already finalized');
    }
    const bitLenHigh: number = Math.floor(this.totalBytes / 0x20000000) >>> 0;
    const bitLenLow: number = ((this.totalBytes % 0x20000000) * 8) >>> 0;
    this.block[this.blockLen] = 0x80;
    this.blockLen += 1;
    if (this.blockLen > 56) {
      for (let i = this.blockLen; i < 64; i++) {
        this.block[i] = 0;
      }
      this.processBlock();
      this.blockLen = 0;
    }
    for (let i = this.blockLen; i < 56; i++) {
      this.block[i] = 0;
    }
    // MD5 encodes the message length in bits as little-endian 64-bit.
    this.block[56] = bitLenLow & 0xff;
    this.block[57] = (bitLenLow >>> 8) & 0xff;
    this.block[58] = (bitLenLow >>> 16) & 0xff;
    this.block[59] = (bitLenLow >>> 24) & 0xff;
    this.block[60] = bitLenHigh & 0xff;
    this.block[61] = (bitLenHigh >>> 8) & 0xff;
    this.block[62] = (bitLenHigh >>> 16) & 0xff;
    this.block[63] = (bitLenHigh >>> 24) & 0xff;
    this.processBlock();
    this.finalized = true;

    const out: Uint8Array = new Uint8Array(16);
    PureMd5Hasher.writeLittleEndian(out, 0, this.stateA);
    PureMd5Hasher.writeLittleEndian(out, 4, this.stateB);
    PureMd5Hasher.writeLittleEndian(out, 8, this.stateC);
    PureMd5Hasher.writeLittleEndian(out, 12, this.stateD);
    return out;
  }

  public digestHex(): string {
    return PureHashUtils.bytesToHex(this.digestBytes());
  }

  private processBlock(): void {
    const words: number[] = [];
    for (let i = 0; i < 16; i++) {
      const base: number = i * 4;
      const word: number = (this.block[base] & 0xff) |
        ((this.block[base + 1] & 0xff) << 8) |
        ((this.block[base + 2] & 0xff) << 16) |
        ((this.block[base + 3] & 0xff) << 24);
      words.push(word);
    }

    let a: number = this.stateA;
    let b: number = this.stateB;
    let c: number = this.stateC;
    let d: number = this.stateD;

    for (let i = 0; i < 64; i++) {
      let f: number = 0;
      let g: number = 0;
      if (i < 16) {
        f = (b & c) | ((~b) & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | ((~d) & c);
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = b ^ c ^ d;
        g = (3 * i + 5) % 16;
      } else {
        f = c ^ (b | (~d));
        g = (7 * i) % 16;
      }
      const sum: number = (f + a + MD5_K[i] + words[g]) | 0;
      const rotated: number = PureMd5Hasher.rotl(sum, MD5_SHIFTS[i]);
      const temp: number = d;
      d = c;
      c = b;
      b = (b + rotated) | 0;
      a = temp;
    }

    this.stateA = (this.stateA + a) | 0;
    this.stateB = (this.stateB + b) | 0;
    this.stateC = (this.stateC + c) | 0;
    this.stateD = (this.stateD + d) | 0;
  }

  private static rotl(value: number, bits: number): number {
    return ((value << bits) | (value >>> (32 - bits))) | 0;
  }

  private static writeLittleEndian(out: Uint8Array, offset: number, value: number): void {
    out[offset] = value & 0xff;
    out[offset + 1] = (value >>> 8) & 0xff;
    out[offset + 2] = (value >>> 16) & 0xff;
    out[offset + 3] = (value >>> 24) & 0xff;
  }
}

/**
 * Pure ArkTS SHA-1 (FIPS 180-4) incremental hasher.
 */
class PureSha1Hasher {
  private stateH0: number = 0x67452301;
  private stateH1: number = 0xefcdab89;
  private stateH2: number = 0x98badcfe;
  private stateH3: number = 0x10325476;
  private stateH4: number = 0xc3d2e1f0;
  private readonly block: Uint8Array = new Uint8Array(64);
  private blockLen: number = 0;
  private totalBytes: number = 0;
  private finalized: boolean = false;

  public update(data: Uint8Array): void {
    if (this.finalized) {
      throw new Error('SHA-1 hasher already finalized');
    }
    this.totalBytes += data.byteLength;
    let offset: number = 0;
    while (offset < data.byteLength) {
      const need: number = 64 - this.blockLen;
      const available: number = data.byteLength - offset;
      const take: number = available < need ? available : need;
      for (let i = 0; i < take; i++) {
        this.block[this.blockLen + i] = data[offset + i];
      }
      this.blockLen += take;
      offset += take;
      if (this.blockLen === 64) {
        this.processBlock();
        this.blockLen = 0;
      }
    }
  }

  public digestBytes(): Uint8Array {
    if (this.finalized) {
      throw new Error('SHA-1 hasher already finalized');
    }
    const bitLenHigh: number = Math.floor(this.totalBytes / 0x20000000) >>> 0;
    const bitLenLow: number = ((this.totalBytes % 0x20000000) * 8) >>> 0;
    this.block[this.blockLen] = 0x80;
    this.blockLen += 1;
    if (this.blockLen > 56) {
      for (let i = this.blockLen; i < 64; i++) {
        this.block[i] = 0;
      }
      this.processBlock();
      this.blockLen = 0;
    }
    for (let i = this.blockLen; i < 56; i++) {
      this.block[i] = 0;
    }
    // SHA-1 encodes the message length in bits as big-endian 64-bit.
    this.block[56] = (bitLenHigh >>> 24) & 0xff;
    this.block[57] = (bitLenHigh >>> 16) & 0xff;
    this.block[58] = (bitLenHigh >>> 8) & 0xff;
    this.block[59] = bitLenHigh & 0xff;
    this.block[60] = (bitLenLow >>> 24) & 0xff;
    this.block[61] = (bitLenLow >>> 16) & 0xff;
    this.block[62] = (bitLenLow >>> 8) & 0xff;
    this.block[63] = bitLenLow & 0xff;
    this.processBlock();
    this.finalized = true;

    const out: Uint8Array = new Uint8Array(20);
    PureSha1Hasher.writeBigEndian(out, 0, this.stateH0);
    PureSha1Hasher.writeBigEndian(out, 4, this.stateH1);
    PureSha1Hasher.writeBigEndian(out, 8, this.stateH2);
    PureSha1Hasher.writeBigEndian(out, 12, this.stateH3);
    PureSha1Hasher.writeBigEndian(out, 16, this.stateH4);
    return out;
  }

  public digestHex(): string {
    return PureHashUtils.bytesToHex(this.digestBytes());
  }

  private processBlock(): void {
    const w: number[] = [];
    for (let i = 0; i < 16; i++) {
      const base: number = i * 4;
      const word: number = ((this.block[base] & 0xff) << 24) |
        ((this.block[base + 1] & 0xff) << 16) |
        ((this.block[base + 2] & 0xff) << 8) |
        (this.block[base + 3] & 0xff);
      w.push(word);
    }
    for (let i = 16; i < 80; i++) {
      const value: number = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
      w.push(PureSha1Hasher.rotl(value, 1));
    }

    let a: number = this.stateH0;
    let b: number = this.stateH1;
    let c: number = this.stateH2;
    let d: number = this.stateH3;
    let e: number = this.stateH4;

    for (let i = 0; i < 80; i++) {
      let f: number = 0;
      let k: number = 0;
      if (i < 20) {
        f = (b & c) | ((~b) & d);
        k = 0x5a827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ed9eba1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8f1bbcdc;
      } else {
        f = b ^ c ^ d;
        k = 0xca62c1d6;
      }
      const temp: number = (PureSha1Hasher.rotl(a, 5) + f + e + k + w[i]) | 0;
      e = d;
      d = c;
      c = PureSha1Hasher.rotl(b, 30);
      b = a;
      a = temp;
    }

    this.stateH0 = (this.stateH0 + a) | 0;
    this.stateH1 = (this.stateH1 + b) | 0;
    this.stateH2 = (this.stateH2 + c) | 0;
    this.stateH3 = (this.stateH3 + d) | 0;
    this.stateH4 = (this.stateH4 + e) | 0;
  }

  private static rotl(value: number, bits: number): number {
    return ((value << bits) | (value >>> (32 - bits))) | 0;
  }

  private static writeBigEndian(out: Uint8Array, offset: number, value: number): void {
    out[offset] = (value >>> 24) & 0xff;
    out[offset + 1] = (value >>> 16) & 0xff;
    out[offset + 2] = (value >>> 8) & 0xff;
    out[offset + 3] = value & 0xff;
  }
}

/**
 * Self-contained pure ArkTS hash implementations. They have no platform
 * dependencies and can be unit-tested directly on any JS runtime.
 */
export class PureHashUtils {
  private constructor() {
  }

  public static utf8Encode(text: string): Uint8Array {
    const bytes: number[] = [];
    for (let i = 0; i < text.length; i++) {
      let code: number = text.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff) {
        if (i + 1 < text.length) {
          const next: number = text.charCodeAt(i + 1);
          if (next >= 0xdc00 && next <= 0xdfff) {
            code = 0x10000 + ((code - 0xd800) << 10) + (next - 0xdc00);
            i += 1;
          } else {
            code = 0xfffd;
          }
        } else {
          code = 0xfffd;
        }
      } else if (code >= 0xdc00 && code <= 0xdfff) {
        code = 0xfffd;
      }

      if (code < 0x80) {
        bytes.push(code);
      } else if (code < 0x800) {
        bytes.push(0xc0 | (code >> 6));
        bytes.push(0x80 | (code & 0x3f));
      } else if (code < 0x10000) {
        bytes.push(0xe0 | (code >> 12));
        bytes.push(0x80 | ((code >> 6) & 0x3f));
        bytes.push(0x80 | (code & 0x3f));
      } else {
        bytes.push(0xf0 | (code >> 18));
        bytes.push(0x80 | ((code >> 12) & 0x3f));
        bytes.push(0x80 | ((code >> 6) & 0x3f));
        bytes.push(0x80 | (code & 0x3f));
      }
    }
    const result: Uint8Array = new Uint8Array(bytes.length);
    for (let i = 0; i < bytes.length; i++) {
      result[i] = bytes[i];
    }
    return result;
  }

  public static bytesToHex(bytes: Uint8Array): string {
    const parts: string[] = [];
    for (let i = 0; i < bytes.byteLength; i++) {
      const value: number = bytes[i] & 0xff;
      parts.push(HEX_DIGITS.charAt((value >>> 4) & 0x0f) + HEX_DIGITS.charAt(value & 0x0f));
    }
    return parts.join('');
  }

  public static md5Bytes(data: Uint8Array): Uint8Array {
    const hasher: PureMd5Hasher = new PureMd5Hasher();
    hasher.update(data);
    return hasher.digestBytes();
  }

  public static md5Hex(data: Uint8Array): string {
    const hasher: PureMd5Hasher = new PureMd5Hasher();
    hasher.update(data);
    return hasher.digestHex();
  }

  public static md5Text(text: string): string {
    return PureHashUtils.md5Hex(PureHashUtils.utf8Encode(text));
  }

  public static sha1Bytes(data: Uint8Array): Uint8Array {
    const hasher: PureSha1Hasher = new PureSha1Hasher();
    hasher.update(data);
    return hasher.digestBytes();
  }

  public static sha1Hex(data: Uint8Array): string {
    const hasher: PureSha1Hasher = new PureSha1Hasher();
    hasher.update(data);
    return hasher.digestHex();
  }

  public static sha1Text(text: string): string {
    return PureHashUtils.sha1Hex(PureHashUtils.utf8Encode(text));
  }
}

/**
 * Public hashing facade.
 *
 * Byte/string hashes are synchronous and return lowercase hexadecimal strings.
 * They prefer CryptoArchitecture Kit and transparently fall back to PureHashUtils
 * when the native digest framework is unavailable.
 */
export class HashUtils {
  private constructor() {
  }

  public static md5Bytes(data: Uint8Array): string {
    const nativeHex: string | undefined = HashUtils.nativeDigest('MD5', data);
    if (nativeHex !== undefined) {
      return nativeHex;
    }
    return PureHashUtils.md5Hex(data);
  }

  public static md5String(text: string): string {
    return HashUtils.md5Bytes(PureHashUtils.utf8Encode(text));
  }

  public static sha1Bytes(data: Uint8Array): string {
    const nativeHex: string | undefined = HashUtils.nativeDigest('SHA1', data);
    if (nativeHex !== undefined) {
      return nativeHex;
    }
    return PureHashUtils.sha1Hex(data);
  }

  public static sha1String(text: string): string {
    return HashUtils.sha1Bytes(PureHashUtils.utf8Encode(text));
  }

  /**
   * Hash a file with SHA-1. Streams the file in 64 KiB chunks through the
   * native digest engine, falling back to the pure ArkTS implementation.
   */
  public static async sha1File(filePath: string): Promise<CoreResult<string>> {
    return HashUtils.sha1FileSync(filePath);
  }

  /**
   * Synchronous variant of sha1File() for callers that already run off the UI
   * path or need a quick verification result.
   */
  public static sha1FileSync(filePath: string): CoreResult<string> {
    if (filePath.length === 0) {
      return ResultFactory.failure<string>('HASH_INVALID_PATH', '文件路径为空');
    }
    try {
      if (!fs.accessSync(filePath)) {
        return ResultFactory.failure<string>('HASH_FILE_NOT_FOUND', `文件不存在: ${filePath}`);
      }
      const stat: fs.Stat = fs.statSync(filePath);
      if (stat.isDirectory()) {
        return ResultFactory.failure<string>('HASH_FILE_IS_DIRECTORY', `路径是目录: ${filePath}`);
      }
      const nativeHex: string | undefined = HashUtils.nativeSha1File(filePath);
      if (nativeHex !== undefined) {
        return ResultFactory.success<string>(nativeHex);
      }
      const pureHex: string = HashUtils.pureSha1File(filePath);
      return ResultFactory.success<string>(pureHex);
    } catch (error) {
      return ResultFactory.failure<string>(
        'HASH_SHA1_FILE_FAILED',
        `计算文件 SHA-1 失败: ${filePath}`,
        HashUtils.describeError(error as Object)
      );
    }
  }

  private static nativeDigest(algName: string, data: Uint8Array): string | undefined {
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd(algName);
      const blob: cryptoFramework.DataBlob = { data: data };
      md.updateSync(blob);
      const digest: cryptoFramework.DataBlob = md.digestSync();
      const hex: string = PureHashUtils.bytesToHex(digest.data);
      const expectedLength: number = algName === 'MD5' ? 32 : 40;
      if (hex.length !== expectedLength) {
        return undefined;
      }
      return hex;
    } catch (error) {
      return undefined;
    }
  }

  private static nativeSha1File(filePath: string): string | undefined {
    let file: fs.File | undefined = undefined;
    try {
      const md: cryptoFramework.Md = cryptoFramework.createMd('SHA1');
      file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      const chunkBuffer: ArrayBuffer = new ArrayBuffer(HASH_READ_CHUNK_BYTES);
      while (true) {
        const bytesRead: number = fs.readSync(file.fd, chunkBuffer);
        if (bytesRead <= 0) {
          break;
        }
        const blob: cryptoFramework.DataBlob = {
          data: new Uint8Array(chunkBuffer, 0, bytesRead)
        };
        md.updateSync(blob);
      }
      const digest: cryptoFramework.DataBlob = md.digestSync();
      const hex: string = PureHashUtils.bytesToHex(digest.data);
      if (hex.length !== 40) {
        return undefined;
      }
      return hex;
    } catch (error) {
      return undefined;
    } finally {
      if (file !== undefined) {
        try {
          fs.closeSync(file);
        } catch (closeError) {
          // Closing a read-only descriptor is best effort.
        }
      }
    }
  }

  private static pureSha1File(filePath: string): string {
    const hasher: PureSha1Hasher = new PureSha1Hasher();
    const file: fs.File = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    try {
      const chunkBuffer: ArrayBuffer = new ArrayBuffer(HASH_READ_CHUNK_BYTES);
      while (true) {
        const bytesRead: number = fs.readSync(file.fd, chunkBuffer);
        if (bytesRead <= 0) {
          break;
        }
        hasher.update(new Uint8Array(chunkBuffer, 0, bytesRead));
      }
      return hasher.digestHex();
    } finally {
      fs.closeSync(file);
    }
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
