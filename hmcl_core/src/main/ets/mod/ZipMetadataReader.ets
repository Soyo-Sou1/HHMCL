import { fileIo as fs } from '@kit.CoreFileKit';
import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import { LocalModInfo, ModLoaderType, ModpackManifest } from './ModModels';

const ZIP_EOCD_SIGNATURE: number = 0x06054b50;
const ZIP_CENTRAL_SIGNATURE: number = 0x02014b50;
const ZIP_LOCAL_SIGNATURE: number = 0x04034b50;
const INFLATE_DEFAULT_MAX_OUTPUT: number = 64 * 1024 * 1024;

const LENGTH_BASE: number[] = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
];
const LENGTH_EXTRA: number[] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
];
const DISTANCE_BASE: number[] = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
];
const DISTANCE_EXTRA: number[] = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
];
const CODE_LENGTH_ORDER: number[] = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
];

export interface ZipEntryInfo {
  name: string;
  method: number;
  compressedSize: number;
  uncompressedSize: number;
  localHeaderOffset: number;
}

export interface ZipModMetadata {
  modId: string;
  displayName: string;
  version: string;
  description: string;
  authors: string[];
  loader: ModLoaderType;
}

interface ZipArchive {
  filePath: string;
  fileSize: number;
  entries: ZipEntryInfo[];
}

interface HuffmanTable {
  counts: number[];
  symbols: number[];
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

interface FabricAuthorEntry {
  name?: string;
}

interface RawFabricModJson {
  id?: string;
  version?: string;
  name?: string;
  description?: string;
  authors?: Array<string | FabricAuthorEntry>;
}

interface RawMcmodEntry {
  modid?: string;
  modId?: string;
  name?: string;
  version?: string;
  description?: string;
  authorList?: string[];
  authors?: string[];
  author?: string;
}

interface RawMcmodInfoContainer {
  modList?: RawMcmodEntry[];
}

interface RawMrpackIndex {
  name?: string;
  versionId?: string;
  summary?: string;
  files?: Object[];
  dependencies?: Record<string, string>;
}

/**
 * Bit reader for raw DEFLATE streams (LSB-first bit ordering).
 */
class InflateBitReader {
  private readonly data: Uint8Array;
  private bytePos: number = 0;
  private bitBuffer: number = 0;
  private bitCount: number = 0;

  public constructor(data: Uint8Array) {
    this.data = data;
  }

  public readBits(count: number): number {
    if (count === 0) {
      return 0;
    }
    while (this.bitCount < count) {
      if (this.bytePos >= this.data.length) {
        throw new Error('DEFLATE 数据意外结束');
      }
      this.bitBuffer |= (this.data[this.bytePos] & 0xff) << this.bitCount;
      this.bytePos += 1;
      this.bitCount += 8;
    }
    const mask: number = (1 << count) - 1;
    const result: number = this.bitBuffer & mask;
    this.bitBuffer = this.bitBuffer >>> count;
    this.bitCount -= count;
    return result;
  }

  public alignToByte(): void {
    this.bitBuffer = 0;
    this.bitCount = 0;
  }

  public readByteAligned(): number {
    if (this.bytePos >= this.data.length) {
      throw new Error('DEFLATE 数据意外结束');
    }
    const value: number = this.data[this.bytePos] & 0xff;
    this.bytePos += 1;
    return value;
  }
}

/**
 * Canonical Huffman table and decode routine (puff-style).
 */
class InflateHuffman {
  public static build(lengths: number[], maxBits: number): HuffmanTable {
    const counts: number[] = [];
    for (let i = 0; i <= maxBits; i++) {
      counts.push(0);
    }
    for (const length of lengths) {
      if (length < 0 || length > maxBits) {
        throw new Error('无效的 Huffman 码长');
      }
      counts[length] += 1;
    }
    let left: number = 1;
    for (let len = 1; len <= maxBits; len++) {
      left = left << 1;
      left -= counts[len];
      if (left < 0) {
        throw new Error('Huffman 树过度订阅');
      }
    }
    const offsets: number[] = [];
    for (let i = 0; i <= maxBits; i++) {
      offsets.push(0);
    }
    let runningOffset: number = 0;
    for (let len = 1; len <= maxBits; len++) {
      offsets[len] = runningOffset;
      runningOffset += counts[len];
    }
    const nextOffsets: number[] = [];
    for (let i = 0; i <= maxBits; i++) {
      nextOffsets.push(offsets[i]);
    }
    const symbols: number[] = [];
    for (let i = 0; i < lengths.length; i++) {
      symbols.push(0);
    }
    for (let symbol = 0; symbol < lengths.length; symbol++) {
      const len: number = lengths[symbol];
      if (len !== 0) {
        symbols[nextOffsets[len]] = symbol;
        nextOffsets[len] += 1;
      }
    }
    const table: HuffmanTable = { counts: counts, symbols: symbols };
    return table;
  }

  public static decode(reader: InflateBitReader, table: HuffmanTable, maxBits: number): number {
    let code: number = 0;
    let first: number = 0;
    let index: number = 0;
    for (let len = 1; len <= maxBits; len++) {
      code |= reader.readBits(1);
      const count: number = table.counts[len];
      if (code - count < first) {
        const symbolIndex: number = index + (code - first);
        if (symbolIndex < 0 || symbolIndex >= table.symbols.length) {
          throw new Error('无效的 Huffman 符号');
        }
        return table.symbols[symbolIndex];
      }
      index += count;
      first += count;
      first = first << 1;
      code = code << 1;
    }
    throw new Error('无效的 Huffman 编码');
  }
}

/**
 * Pure ArkTS raw DEFLATE decoder supporting stored, fixed Huffman and dynamic
 * Huffman blocks (RFC 1951).
 */
class InflateDecoder {
  private readonly reader: InflateBitReader;
  private readonly output: number[] = [];
  private readonly maxOutput: number;

  public constructor(data: Uint8Array, expectedSize: number) {
    this.reader = new InflateBitReader(data);
    this.maxOutput = expectedSize > 0
      ? expectedSize
      : INFLATE_DEFAULT_MAX_OUTPUT;
  }

  public run(): Uint8Array {
    let finalBlock: number = 0;
    do {
      finalBlock = this.reader.readBits(1);
      const blockType: number = this.reader.readBits(2);
      if (blockType === 0) {
        this.readStoredBlock();
      } else if (blockType === 1) {
        this.readFixedHuffmanBlock();
      } else if (blockType === 2) {
        this.readDynamicHuffmanBlock();
      } else {
        throw new Error('无效的 DEFLATE 块类型');
      }
    } while (finalBlock === 0);
    const result: Uint8Array = new Uint8Array(this.output.length);
    for (let i = 0; i < this.output.length; i++) {
      result[i] = this.output[i];
    }
    return result;
  }

  private appendByte(value: number): void {
    if (this.output.length >= this.maxOutput) {
      throw new Error('DEFLATE 输出超过预期大小');
    }
    this.output.push(value & 0xff);
  }

  private readStoredBlock(): void {
    this.reader.alignToByte();
    const length: number = this.reader.readByteAligned() |
      (this.reader.readByteAligned() << 8);
    const inverseLength: number = this.reader.readByteAligned() |
      (this.reader.readByteAligned() << 8);
    if (((~length) & 0xffff) !== inverseLength) {
      throw new Error('DEFLATE 存储块长度校验失败');
    }
    for (let i = 0; i < length; i++) {
      this.appendByte(this.reader.readByteAligned());
    }
  }

  private readFixedHuffmanBlock(): void {
    const literalLengths: number[] = [];
    for (let i = 0; i < 288; i++) {
      if (i < 144) {
        literalLengths.push(8);
      } else if (i < 256) {
        literalLengths.push(9);
      } else if (i < 280) {
        literalLengths.push(7);
      } else {
        literalLengths.push(8);
      }
    }
    const distanceLengths: number[] = [];
    for (let i = 0; i < 32; i++) {
      distanceLengths.push(5);
    }
    const literalTable: HuffmanTable = InflateHuffman.build(literalLengths, 15);
    const distanceTable: HuffmanTable = InflateHuffman.build(distanceLengths, 15);
    this.decodeHuffmanData(literalTable, distanceTable);
  }

  private readDynamicHuffmanBlock(): void {
    const hlit: number = this.reader.readBits(5) + 257;
    const hdist: number = this.reader.readBits(5) + 1;
    const hclen: number = this.reader.readBits(4) + 4;
    if (hlit > 286 || hdist > 32) {
      throw new Error('DEFLATE 动态树头参数无效');
    }
    const codeLengthLengths: number[] = [];
    for (let i = 0; i < 19; i++) {
      codeLengthLengths.push(0);
    }
    for (let i = 0; i < hclen; i++) {
      codeLengthLengths[CODE_LENGTH_ORDER[i]] = this.reader.readBits(3);
    }
    const codeLengthTable: HuffmanTable = InflateHuffman.build(codeLengthLengths, 7);
    const total: number = hlit + hdist;
    const lengths: number[] = [];
    while (lengths.length < total) {
      const symbol: number = InflateHuffman.decode(this.reader, codeLengthTable, 7);
      if (symbol < 16) {
        lengths.push(symbol);
      } else if (symbol === 16) {
        if (lengths.length === 0) {
          throw new Error('DEFLATE 重复码缺少前值');
        }
        const previous: number = lengths[lengths.length - 1];
        const repeat: number = 3 + this.reader.readBits(2);
        for (let i = 0; i < repeat; i++) {
          if (lengths.length >= total) {
            throw new Error('DEFLATE 码长重复越界');
          }
          lengths.push(previous);
        }
      } else if (symbol === 17) {
        const repeat: number = 3 + this.reader.readBits(3);
        for (let i = 0; i < repeat; i++) {
          if (lengths.length >= total) {
            throw new Error('DEFLATE 零码长重复越界');
          }
          lengths.push(0);
        }
      } else if (symbol === 18) {
        const repeat: number = 11 + this.reader.readBits(7);
        for (let i = 0; i < repeat; i++) {
          if (lengths.length >= total) {
            throw new Error('DEFLATE 零码长重复越界');
          }
          lengths.push(0);
        }
      } else {
        throw new Error('DEFLATE 码长符号无效');
      }
    }
    const literalLengths: number[] = lengths.slice(0, hlit);
    const distanceLengths: number[] = lengths.slice(hlit, total);
    const literalTable: HuffmanTable = InflateHuffman.build(literalLengths, 15);
    const distanceTable: HuffmanTable = InflateHuffman.build(distanceLengths, 15);
    this.decodeHuffmanData(literalTable, distanceTable);
  }

  private decodeHuffmanData(literalTable: HuffmanTable, distanceTable: HuffmanTable): void {
    while (true) {
      const symbol: number = InflateHuffman.decode(this.reader, literalTable, 15);
      if (symbol < 256) {
        this.appendByte(symbol);
        continue;
      }
      if (symbol === 256) {
        return;
      }
      if (symbol < 257 || symbol > 285) {
        throw new Error('DEFLATE 长度符号无效');
      }
      const lengthIndex: number = symbol - 257;
      const length: number = LENGTH_BASE[lengthIndex] +
        this.reader.readBits(LENGTH_EXTRA[lengthIndex]);
      const distanceSymbol: number = InflateHuffman.decode(this.reader, distanceTable, 15);
      if (distanceSymbol < 0 || distanceSymbol >= DISTANCE_BASE.length) {
        throw new Error('DEFLATE 距离符号无效');
      }
      const distance: number = DISTANCE_BASE[distanceSymbol] +
        this.reader.readBits(DISTANCE_EXTRA[distanceSymbol]);
      if (distance <= 0 || distance > this.output.length) {
        throw new Error('DEFLATE 回溯距离超出输出范围');
      }
      const startIndex: number = this.output.length - distance;
      for (let i = 0; i < length; i++) {
        const value: number = this.output[startIndex + i];
        this.appendByte(value);
      }
    }
  }
}

/**
 * Lightweight ZIP/JAR metadata reader using the central directory.
 * Supports Store (0) and Deflate (8) entries with a pure ArkTS inflater.
 */
export class ZipMetadataReader {
  private constructor() {
  }

  public static async listEntries(filePath: string): Promise<CoreResult<string[]>> {
    const archiveResult: CoreResult<ZipArchive> = await ZipMetadataReader.loadArchive(filePath);
    if (!archiveResult.ok || archiveResult.data === undefined) {
      return ZipMetadataReader.copyFailure<string[]>(
        archiveResult,
        'ZIP_READ_FAILED',
        `读取 ZIP 文件失败: ${filePath}`
      );
    }
    const names: string[] = [];
    for (const entry of archiveResult.data.entries) {
      names.push(entry.name);
    }
    return ResultFactory.success<string[]>(names);
  }

  public static async readEntryBytes(
    filePath: string,
    entryName: string
  ): Promise<CoreResult<Uint8Array | undefined>> {
    const archiveResult: CoreResult<ZipArchive> = await ZipMetadataReader.loadArchive(filePath);
    if (!archiveResult.ok || archiveResult.data === undefined) {
      return ZipMetadataReader.copyFailure<Uint8Array | undefined>(
        archiveResult,
        'ZIP_READ_FAILED',
        `读取 ZIP 文件失败: ${filePath}`
      );
    }
    try {
      const data: Uint8Array | undefined =
        await ZipMetadataReader.extractEntryData(archiveResult.data, entryName);
      return ResultFactory.success<Uint8Array | undefined>(data);
    } catch (error) {
      return ResultFactory.failure<Uint8Array | undefined>(
        'ZIP_ENTRY_EXTRACT_FAILED',
        `解压 ZIP 条目失败: ${entryName}`,
        ZipMetadataReader.describeError(error as Object)
      );
    }
  }

  public static async readEntryText(
    filePath: string,
    entryName: string
  ): Promise<CoreResult<string | undefined>> {
    const archiveResult: CoreResult<ZipArchive> = await ZipMetadataReader.loadArchive(filePath);
    if (!archiveResult.ok || archiveResult.data === undefined) {
      return ZipMetadataReader.copyFailure<string | undefined>(
        archiveResult,
        'ZIP_READ_FAILED',
        `读取 ZIP 文件失败: ${filePath}`
      );
    }
    try {
      const bytes: Uint8Array | undefined =
        await ZipMetadataReader.extractEntryData(archiveResult.data, entryName);
      if (bytes === undefined) {
        return ResultFactory.success<string | undefined>(undefined);
      }
      let text: string = ZipMetadataReader.decodeUtf8(bytes, 0, bytes.length);
      if (text.length > 0 && text.charCodeAt(0) === 0xfeff) {
        text = text.substring(1);
      }
      return ResultFactory.success<string | undefined>(text);
    } catch (error) {
      return ResultFactory.failure<string | undefined>(
        'ZIP_ENTRY_EXTRACT_FAILED',
        `解压 ZIP 条目失败: ${entryName}`,
        ZipMetadataReader.describeError(error as Object)
      );
    }
  }

  /**
   * Read mod metadata from fabric.mod.json, META-INF/neoforge.mods.toml,
   * META-INF/mods.toml or mcmod.info. Missing metadata fields fall back to
   * the JAR file name. Only unreadable/non-ZIP files return failure.
   */
  public static async readModMetadata(filePath: string): Promise<CoreResult<ZipModMetadata>> {
    const archiveResult: CoreResult<ZipArchive> = await ZipMetadataReader.loadArchive(filePath);
    if (!archiveResult.ok || archiveResult.data === undefined) {
      return ZipMetadataReader.copyFailure<ZipModMetadata>(
        archiveResult,
        'ZIP_READ_FAILED',
        `读取 Mod 文件失败: ${filePath}`
      );
    }
    const archive: ZipArchive = archiveResult.data;
    const fileName: string = PathUtils.basename(filePath);
    let found: ZipModMetadata | undefined = undefined;

    // 1. Fabric.
    const fabricText: string | undefined =
      await ZipMetadataReader.extractEntryTextSafe(archive, 'fabric.mod.json');
    if (fabricText !== undefined) {
      found = ZipMetadataReader.parseFabricMetadata(fabricText);
    }

    // 2. NeoForge (1.20.5+ uses neoforge.mods.toml).
    if (found === undefined) {
      const neoForgeText: string | undefined =
        await ZipMetadataReader.extractEntryTextSafe(archive, 'META-INF/neoforge.mods.toml');
      if (neoForgeText !== undefined) {
        found = ZipMetadataReader.parseTomlMetadata(neoForgeText, ModLoaderType.NEOFORGE);
      }
    }

    // 3. Forge / legacy NeoForge mods.toml.
    if (found === undefined) {
      const forgeText: string | undefined =
        await ZipMetadataReader.extractEntryTextSafe(archive, 'META-INF/mods.toml');
      if (forgeText !== undefined) {
        found = ZipMetadataReader.parseTomlMetadata(forgeText, ModLoaderType.FORGE);
      }
    }

    // 4. Legacy Forge mcmod.info.
    if (found === undefined) {
      const mcmodText: string | undefined =
        await ZipMetadataReader.extractEntryTextSafe(archive, 'mcmod.info');
      if (mcmodText !== undefined) {
        found = ZipMetadataReader.parseMcmodInfo(mcmodText);
      }
    }

    return ResultFactory.success<ZipModMetadata>(
      ZipMetadataReader.finalizeMetadata(found, fileName)
    );
  }

  public static async readModInfo(
    filePath: string,
    enabled?: boolean
  ): Promise<CoreResult<LocalModInfo>> {
    const fileName: string = PathUtils.basename(filePath);
    if (filePath.trim().length === 0 || fileName.length === 0) {
      return ResultFactory.failure<LocalModInfo>('MOD_INVALID_PATH', 'Mod 文件路径无效');
    }
    const isEnabled: boolean = enabled !== undefined
      ? enabled
      : !fileName.toLowerCase().endsWith('.jar.disabled');
    const metadataResult: CoreResult<ZipModMetadata> =
      await ZipMetadataReader.readModMetadata(filePath);
    if (!metadataResult.ok || metadataResult.data === undefined) {
      return ZipMetadataReader.copyFailure<LocalModInfo>(
        metadataResult,
        'MOD_METADATA_FAILED',
        `解析 Mod 元数据失败: ${filePath}`
      );
    }
    const sizeResult: CoreResult<number> = await FileSystemHelper.getFileSize(filePath);
    const fileSize: number = (sizeResult.ok && sizeResult.data !== undefined)
      ? sizeResult.data
      : 0;
    const meta: ZipModMetadata = metadataResult.data;
    const info: LocalModInfo = {
      fileName: fileName,
      filePath: filePath,
      fileSizeBytes: fileSize,
      enabled: isEnabled,
      modId: meta.modId,
      displayName: meta.displayName,
      version: meta.version,
      description: meta.description,
      authors: meta.authors,
      loader: meta.loader
    };
    return ResultFactory.success<LocalModInfo>(info);
  }

  public static async readMrpackManifest(filePath: string): Promise<CoreResult<ModpackManifest>> {
    const archiveResult: CoreResult<ZipArchive> = await ZipMetadataReader.loadArchive(filePath);
    if (!archiveResult.ok || archiveResult.data === undefined) {
      return ZipMetadataReader.copyFailure<ModpackManifest>(
        archiveResult,
        'MRPACK_READ_FAILED',
        `读取 mrpack 文件失败: ${filePath}`
      );
    }
    let text: string | undefined = undefined;
    try {
      const bytes: Uint8Array | undefined =
        await ZipMetadataReader.extractEntryData(archiveResult.data, 'modrinth.index.json');
      if (bytes !== undefined) {
        text = ZipMetadataReader.decodeUtf8(bytes, 0, bytes.length);
        if (text.length > 0 && text.charCodeAt(0) === 0xfeff) {
          text = text.substring(1);
        }
      }
    } catch (error) {
      return ResultFactory.failure<ModpackManifest>(
        'MRPACK_ENTRY_EXTRACT_FAILED',
        '解压 modrinth.index.json 失败',
        ZipMetadataReader.describeError(error as Object)
      );
    }
    if (text === undefined) {
      return ResultFactory.failure<ModpackManifest>(
        'MRPACK_MANIFEST_NOT_FOUND',
        'mrpack 中缺少 modrinth.index.json'
      );
    }
    let raw: RawMrpackIndex;
    try {
      raw = JSON.parse(text) as RawMrpackIndex;
    } catch (error) {
      return ResultFactory.failure<ModpackManifest>(
        'MRPACK_MANIFEST_PARSE_FAILED',
        'modrinth.index.json 不是有效 JSON',
        ZipMetadataReader.describeError(error as Object)
      );
    }
    if (raw === undefined || raw === null) {
      return ResultFactory.failure<ModpackManifest>(
        'MRPACK_MANIFEST_PARSE_FAILED',
        'modrinth.index.json 内容为空'
      );
    }
    const dependencies: Record<string, string> = (raw.dependencies !== undefined &&
      raw.dependencies !== null) ? raw.dependencies : {};
    const minecraftVersion: string = ZipMetadataReader.readDependency(dependencies, 'minecraft');
    let loader: ModLoaderType = ModLoaderType.UNKNOWN;
    let loaderVersion: string = '';
    if (dependencies['fabric-loader'] !== undefined) {
      loader = ModLoaderType.FABRIC;
      loaderVersion = dependencies['fabric-loader'];
    } else if (dependencies['quilt-loader'] !== undefined) {
      loader = ModLoaderType.QUILT;
      loaderVersion = dependencies['quilt-loader'];
    } else if (dependencies['neoforge'] !== undefined) {
      loader = ModLoaderType.NEOFORGE;
      loaderVersion = dependencies['neoforge'];
    } else if (dependencies['forge'] !== undefined) {
      loader = ModLoaderType.FORGE;
      loaderVersion = dependencies['forge'];
    } else if (minecraftVersion.length > 0) {
      loader = ModLoaderType.VANILLA;
    }
    const fallbackName: string = ZipMetadataReader.deriveFallbackId(PathUtils.basename(filePath));
    const manifest: ModpackManifest = {
      format: 'mrpack',
      name: raw.name !== undefined && raw.name.length > 0 ? raw.name : fallbackName,
      versionId: raw.versionId !== undefined ? raw.versionId : '',
      summary: raw.summary !== undefined ? raw.summary : '',
      minecraftVersion: minecraftVersion,
      loader: loader,
      fileCount: (raw.files !== undefined && Array.isArray(raw.files)) ? raw.files.length : 0
    };
    if (loaderVersion.length > 0) {
      manifest.loaderVersion = loaderVersion;
    }
    return ResultFactory.success<ModpackManifest>(manifest);
  }

  /**
   * Public raw DEFLATE helper (useful for unit tests of the pure inflater).
   */
  public static inflateRaw(compressed: Uint8Array, expectedSize: number = 0): CoreResult<Uint8Array> {
    try {
      const decoder: InflateDecoder = new InflateDecoder(compressed, expectedSize);
      return ResultFactory.success<Uint8Array>(decoder.run());
    } catch (error) {
      return ResultFactory.failure<Uint8Array>(
        'INFLATE_FAILED',
        '纯 ArkTS DEFLATE 解压失败',
        ZipMetadataReader.describeError(error as Object)
      );
    }
  }

  // ---------------------------------------------------------------------------
  // ZIP archive parsing
  // ---------------------------------------------------------------------------

  private static async readFileRange(
    fd: number,
    offset: number,
    length: number
  ): Promise<Uint8Array> {
    if (length <= 0) {
      return new Uint8Array(0);
    }
    const out: Uint8Array = new Uint8Array(length);
    const chunkSize: number = Math.min(length, 512 * 1024);
    const chunkBuf: ArrayBuffer = new ArrayBuffer(chunkSize);
    let totalRead: number = 0;
    while (totalRead < length) {
      const toRead: number = Math.min(chunkSize, length - totalRead);
      const readLen: number = await fs.read(fd, chunkBuf, {
        offset: offset + totalRead,
        length: toRead
      });
      if (readLen <= 0) {
        break;
      }
      out.set(new Uint8Array(chunkBuf, 0, readLen), totalRead);
      totalRead += readLen;
    }
    return totalRead === length ? out : out.subarray(0, totalRead);
  }

  private static async loadArchive(filePath: string): Promise<CoreResult<ZipArchive>> {
    if (filePath.trim().length === 0) {
      return ResultFactory.failure<ZipArchive>('ZIP_INVALID_PATH', 'ZIP 文件路径为空');
    }
    if (!FileSystemHelper.isFileSync(filePath)) {
      return ResultFactory.failure<ZipArchive>('ZIP_FILE_NOT_FOUND', `文件不存在: ${filePath}`);
    }
    let file: fs.File | undefined = undefined;
    try {
      file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      const fileSize: number = fs.statSync(file.fd).size;
      if (fileSize < 22) {
        throw new Error('ZIP 文件过短');
      }
      const tailLen: number = Math.min(fileSize, 22 + 65535);
      const tailStart: number = fileSize - tailLen;
      const tail: Uint8Array = await ZipMetadataReader.readFileRange(file.fd, tailStart, tailLen);
      let eocdOffset: number = -1;
      for (let i = tail.length - 22; i >= 0; i--) {
        if (ZipMetadataReader.readUint32(tail, i) === ZIP_EOCD_SIGNATURE) {
          const commentLength: number = ZipMetadataReader.readUint16(tail, i + 20);
          if (i + 22 + commentLength === tail.length) {
            eocdOffset = i;
            break;
          }
        }
      }
      if (eocdOffset < 0) {
        throw new Error('未找到 ZIP End of Central Directory');
      }
      const totalEntries: number = ZipMetadataReader.readUint16(tail, eocdOffset + 10);
      const centralSize: number = ZipMetadataReader.readUint32(tail, eocdOffset + 12);
      const centralOffset: number = ZipMetadataReader.readUint32(tail, eocdOffset + 16);
      if (totalEntries === 0xffff || centralSize === 0xffffffff || centralOffset === 0xffffffff) {
        throw new Error('暂不支持 ZIP64 归档');
      }
      if (centralOffset > fileSize || centralOffset + centralSize > fileSize) {
        throw new Error('ZIP 中央目录越界');
      }
      const centralBytes: Uint8Array =
        await ZipMetadataReader.readFileRange(file.fd, centralOffset, centralSize);
      const entries: ZipEntryInfo[] =
        ZipMetadataReader.parseCentralDirectory(centralBytes, totalEntries, fileSize);
      const archive: ZipArchive = {
        filePath: filePath,
        fileSize: fileSize,
        entries: entries
      };
      return ResultFactory.success<ZipArchive>(archive);
    } catch (error) {
      return ResultFactory.failure<ZipArchive>(
        'ZIP_INVALID_ARCHIVE',
        `不是有效的 ZIP/JAR 文件: ${filePath}`,
        ZipMetadataReader.describeError(error as Object)
      );
    } finally {
      if (file !== undefined) {
        try {
          fs.closeSync(file);
        } catch (error) {
          // Best effort.
        }
      }
    }
  }

  private static parseCentralDirectory(
    data: Uint8Array,
    totalEntries: number,
    fileSize: number
  ): ZipEntryInfo[] {
    const entries: ZipEntryInfo[] = [];
    let position: number = 0;
    const centralEnd: number = data.length;
    for (let i = 0; i < totalEntries; i++) {
      if (position + 46 > centralEnd) {
        throw new Error('ZIP 中央目录条目被截断');
      }
      if (ZipMetadataReader.readUint32(data, position) !== ZIP_CENTRAL_SIGNATURE) {
        throw new Error('ZIP 中央目录签名无效');
      }
      const method: number = ZipMetadataReader.readUint16(data, position + 10);
      const compressedSize: number = ZipMetadataReader.readUint32(data, position + 20);
      const uncompressedSize: number = ZipMetadataReader.readUint32(data, position + 24);
      const nameLength: number = ZipMetadataReader.readUint16(data, position + 28);
      const extraLength: number = ZipMetadataReader.readUint16(data, position + 30);
      const commentLength: number = ZipMetadataReader.readUint16(data, position + 32);
      const localHeaderOffset: number = ZipMetadataReader.readUint32(data, position + 42);
      const nextPosition: number =
        position + 46 + nameLength + extraLength + commentLength;
      if (nextPosition > centralEnd || position + 46 + nameLength > centralEnd) {
        throw new Error('ZIP 中央目录条目越界');
      }
      if (localHeaderOffset > fileSize) {
        throw new Error('ZIP 本地文件头偏移越界');
      }
      const name: string =
        ZipMetadataReader.decodeUtf8(data, position + 46, nameLength);
      const entry: ZipEntryInfo = {
        name: name,
        method: method,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        localHeaderOffset: localHeaderOffset
      };
      entries.push(entry);
      position = nextPosition;
    }
    return entries;
  }

  private static async extractEntryData(
    archive: ZipArchive,
    entryName: string
  ): Promise<Uint8Array | undefined> {
    let target: ZipEntryInfo | undefined = undefined;
    for (const entry of archive.entries) {
      if (entry.name === entryName) {
        target = entry;
        break;
      }
    }
    if (target === undefined) {
      return undefined;
    }
    const offset: number = target.localHeaderOffset;
    if (offset + 30 > archive.fileSize) {
      throw new Error('ZIP 本地文件头越界');
    }
    let file: fs.File | undefined = undefined;
    let compressed: Uint8Array;
    try {
      file = fs.openSync(archive.filePath, fs.OpenMode.READ_ONLY);
      const header: Uint8Array = await ZipMetadataReader.readFileRange(file.fd, offset, 30);
      if (header.length < 30 || ZipMetadataReader.readUint32(header, 0) !== ZIP_LOCAL_SIGNATURE) {
        throw new Error('ZIP 本地文件头签名无效');
      }
      const nameLength: number = ZipMetadataReader.readUint16(header, 26);
      const extraLength: number = ZipMetadataReader.readUint16(header, 28);
      const dataStart: number = offset + 30 + nameLength + extraLength;
      const dataEnd: number = dataStart + target.compressedSize;
      if (dataStart > archive.fileSize || dataEnd > archive.fileSize) {
        throw new Error('ZIP 压缩数据越界');
      }
      compressed = await ZipMetadataReader.readFileRange(file.fd, dataStart, target.compressedSize);
      if (compressed.length !== target.compressedSize) {
        throw new Error('ZIP 压缩数据读取不完整');
      }
    } finally {
      if (file !== undefined) {
        try {
          fs.closeSync(file);
        } catch (error) {
          // Best effort.
        }
      }
    }
    let output: Uint8Array;
    if (target.method === 0) {
      output = new Uint8Array(target.compressedSize);
      output.set(compressed);
    } else if (target.method === 8) {
      const decoder: InflateDecoder = new InflateDecoder(compressed, target.uncompressedSize);
      output = decoder.run();
    } else {
      throw new Error(`不支持的 ZIP 压缩方式: ${target.method}`);
    }
    if (target.uncompressedSize > 0 && output.length !== target.uncompressedSize) {
      throw new Error('ZIP 条目解压大小与中央目录不一致');
    }
    return output;
  }

  private static async extractEntryTextSafe(
    archive: ZipArchive,
    entryName: string
  ): Promise<string | undefined> {
    try {
      const bytes: Uint8Array | undefined =
        await ZipMetadataReader.extractEntryData(archive, entryName);
      if (bytes === undefined) {
        return undefined;
      }
      let text: string = ZipMetadataReader.decodeUtf8(bytes, 0, bytes.length);
      if (text.length > 0 && text.charCodeAt(0) === 0xfeff) {
        text = text.substring(1);
      }
      return text;
    } catch (error) {
      HmclLogger.getInstance().warn(
        'ZipMetadataReader',
        `读取 ZIP 条目失败 ${entryName}: ${ZipMetadataReader.describeError(error as Object)}`
      );
      return undefined;
    }
  }

  private static readUint16(data: Uint8Array, offset: number): number {
    if (offset < 0 || offset + 2 > data.length) {
      throw new Error('读取 ZIP 数据越界 (uint16)');
    }
    return (data[offset] & 0xff) | ((data[offset + 1] & 0xff) << 8);
  }

  private static readUint32(data: Uint8Array, offset: number): number {
    if (offset < 0 || offset + 4 > data.length) {
      throw new Error('读取 ZIP 数据越界 (uint32)');
    }
    return ((data[offset] & 0xff) |
      ((data[offset + 1] & 0xff) << 8) |
      ((data[offset + 2] & 0xff) << 16) |
      ((data[offset + 3] & 0xff) << 24)) >>> 0;
  }

  private static decodeUtf8(data: Uint8Array, start: number, length: number): string {
    let result: string = '';
    let i: number = start;
    const end: number = start + length;
    while (i < end) {
      const b0: number = data[i] & 0xff;
      if (b0 < 0x80) {
        result += String.fromCharCode(b0);
        i += 1;
      } else if ((b0 & 0xe0) === 0xc0 && i + 1 < end) {
        const b1: number = data[i + 1] & 0x3f;
        const codePoint: number = ((b0 & 0x1f) << 6) | b1;
        result += String.fromCharCode(codePoint);
        i += 2;
      } else if ((b0 & 0xf0) === 0xe0 && i + 2 < end) {
        const b1: number = data[i + 1] & 0x3f;
        const b2: number = data[i + 2] & 0x3f;
        const codePoint: number = ((b0 & 0x0f) << 12) | (b1 << 6) | b2;
        result += String.fromCharCode(codePoint);
        i += 3;
      } else if ((b0 & 0xf8) === 0xf0 && i + 3 < end) {
        const b1: number = data[i + 1] & 0x3f;
        const b2: number = data[i + 2] & 0x3f;
        const b3: number = data[i + 3] & 0x3f;
        let codePoint: number = ((b0 & 0x07) << 18) | (b1 << 12) | (b2 << 6) | b3;
        if (codePoint > 0xffff) {
          codePoint -= 0x10000;
          const high: number = 0xd800 + (codePoint >> 10);
          const low: number = 0xdc00 + (codePoint & 0x3ff);
          result += String.fromCharCode(high);
          result += String.fromCharCode(low);
        } else {
          result += String.fromCharCode(codePoint);
        }
        i += 4;
      } else {
        result += '\ufffd';
        i += 1;
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Mod metadata parsers
  // ---------------------------------------------------------------------------

  private static parseFabricMetadata(text: string): ZipModMetadata | undefined {
    let raw: RawFabricModJson;
    try {
      raw = JSON.parse(text) as RawFabricModJson;
    } catch (error) {
      return undefined;
    }
    if (raw === undefined || raw === null) {
      return undefined;
    }
    const authors: string[] = [];
    if (raw.authors !== undefined && Array.isArray(raw.authors)) {
      for (const author of raw.authors) {
        if (typeof author === 'string') {
          if (author.trim().length > 0) {
            authors.push(author.trim());
          }
        } else if (author !== undefined && author !== null) {
          const authorEntry: FabricAuthorEntry = author as FabricAuthorEntry;
          if (authorEntry.name !== undefined && authorEntry.name.trim().length > 0) {
            authors.push(authorEntry.name.trim());
          }
        }
      }
    }
    const meta: ZipModMetadata = {
      modId: typeof raw.id === 'string' ? raw.id : '',
      displayName: typeof raw.name === 'string' ? raw.name : '',
      version: typeof raw.version === 'string' ? raw.version : '',
      description: typeof raw.description === 'string' ? raw.description : '',
      authors: authors,
      loader: ModLoaderType.FABRIC
    };
    return meta;
  }

  private static parseTomlMetadata(text: string, loader: ModLoaderType): ZipModMetadata {
    const lines: string[] = text.split('\r\n').join('\n').split('\n');
    let inMods: boolean = false;
    let modId: string = '';
    let displayName: string = '';
    let version: string = '';
    let description: string = '';
    let authorsRaw: string = '';
    let i: number = 0;
    while (i < lines.length) {
      const trimmed: string = lines[i].trim();
      if (trimmed === '[[mods]]') {
        inMods = true;
        i += 1;
        continue;
      }
      if (!inMods) {
        i += 1;
        continue;
      }
      if (trimmed.startsWith('[[') || trimmed.startsWith('[')) {
        break;
      }
      if (trimmed.length === 0 || trimmed.startsWith('#')) {
        i += 1;
        continue;
      }
      const equalsIndex: number = trimmed.indexOf('=');
      if (equalsIndex <= 0) {
        i += 1;
        continue;
      }
      const key: string = trimmed.substring(0, equalsIndex).trim().toLowerCase();
      let rawValue: string = trimmed.substring(equalsIndex + 1).trim();
      let value: string = '';
      if (rawValue.startsWith('"""') || rawValue.startsWith("'''")) {
        const triple: string = rawValue.substring(0, 3);
        let content: string = rawValue.substring(3);
        const closeIndex: number = content.indexOf(triple);
        if (closeIndex >= 0) {
          content = content.substring(0, closeIndex);
        } else {
          const pieces: string[] = [content];
          i += 1;
          while (i < lines.length) {
            const nextLine: string = lines[i];
            const endIndex: number = nextLine.indexOf(triple);
            if (endIndex >= 0) {
              pieces.push(nextLine.substring(0, endIndex));
              break;
            }
            pieces.push(nextLine);
            i += 1;
          }
          content = pieces.join('\n');
        }
        value = triple === '"""'
          ? ZipMetadataReader.decodeTomlBasicString(content)
          : content;
      } else {
        value = ZipMetadataReader.decodeTomlScalar(rawValue);
      }
      if (key === 'modid') {
        modId = value;
      } else if (key === 'displayname') {
        displayName = value;
      } else if (key === 'version') {
        version = value;
      } else if (key === 'description') {
        description = value;
      } else if (key === 'authors') {
        authorsRaw = value;
      }
      i += 1;
    }
    const meta: ZipModMetadata = {
      modId: modId,
      displayName: displayName,
      version: version,
      description: description,
      authors: ZipMetadataReader.parseAuthorList(authorsRaw),
      loader: loader
    };
    return meta;
  }

  private static decodeTomlScalar(raw: string): string {
    const value: string = raw.trim();
    if (value.length === 0) {
      return '';
    }
    if (value.startsWith('"')) {
      let escaped: boolean = false;
      let endIndex: number = -1;
      for (let i = 1; i < value.length; i++) {
        const ch: string = value.charAt(i);
        if (escaped) {
          escaped = false;
          continue;
        }
        if (ch === '\\') {
          escaped = true;
          continue;
        }
        if (ch === '"') {
          endIndex = i;
          break;
        }
      }
      const content: string = endIndex >= 0
        ? value.substring(1, endIndex)
        : value.substring(1);
      return ZipMetadataReader.decodeTomlBasicString(content);
    }
    if (value.startsWith("'")) {
      const endIndex: number = value.indexOf("'", 1);
      return endIndex >= 0 ? value.substring(1, endIndex) : value.substring(1);
    }
    const commentIndex: number = value.indexOf(' #');
    if (commentIndex >= 0) {
      return value.substring(0, commentIndex).trim();
    }
    return value;
  }

  private static decodeTomlBasicString(content: string): string {
    let result: string = '';
    for (let i = 0; i < content.length; i++) {
      const ch: string = content.charAt(i);
      if (ch !== '\\' || i + 1 >= content.length) {
        result += ch;
        continue;
      }
      const next: string = content.charAt(i + 1);
      if (next === 'n') {
        result += '\n';
      } else if (next === 't') {
        result += '\t';
      } else if (next === 'r') {
        result += '\r';
      } else if (next === '"' || next === '\\' || next === "'") {
        result += next;
      } else {
        result += next;
      }
      i += 1;
    }
    return result;
  }

  private static parseAuthorList(raw: string): string[] {
    const authors: string[] = [];
    const value: string = raw.trim();
    if (value.length === 0) {
      return authors;
    }
    if (value.startsWith('[')) {
      const endIndex: number = value.lastIndexOf(']');
      const inner: string = endIndex > 0 ? value.substring(1, endIndex) : value.substring(1);
      let current: string = '';
      let quote: string = '';
      let escaped: boolean = false;
      for (let i = 0; i < inner.length; i++) {
        const ch: string = inner.charAt(i);
        if (escaped) {
          current += ch;
          escaped = false;
          continue;
        }
        if (ch === '\\' && quote === '"') {
          current += ch;
          escaped = true;
          continue;
        }
        if (quote.length > 0) {
          if (ch === quote) {
            quote = '';
          }
          current += ch;
        } else if (ch === '"' || ch === "'") {
          quote = ch;
          current += ch;
        } else if (ch === ',') {
          const author: string = ZipMetadataReader.decodeTomlScalar(current).trim();
          if (author.length > 0) {
            authors.push(author);
          }
          current = '';
        } else {
          current += ch;
        }
      }
      const last: string = ZipMetadataReader.decodeTomlScalar(current).trim();
      if (last.length > 0) {
        authors.push(last);
      }
      return authors;
    }
    const parts: string[] = value.split(',');
    for (const part of parts) {
      const author: string = ZipMetadataReader.decodeTomlScalar(part).trim();
      if (author.length > 0) {
        authors.push(author);
      }
    }
    return authors;
  }

  private static parseMcmodInfo(text: string): ZipModMetadata | undefined {
    let parsed: Object;
    try {
      parsed = JSON.parse(text) as Object;
    } catch (error) {
      return undefined;
    }
    if (parsed === undefined || parsed === null) {
      return undefined;
    }
    let entries: RawMcmodEntry[] = [];
    if (Array.isArray(parsed)) {
      entries = parsed as RawMcmodEntry[];
    } else {
      const container: RawMcmodInfoContainer = parsed as RawMcmodInfoContainer;
      if (container.modList !== undefined && Array.isArray(container.modList)) {
        entries = container.modList;
      }
    }
    for (const entry of entries) {
      if (entry === undefined || entry === null) {
        continue;
      }
      const authors: string[] = [];
      if (entry.authorList !== undefined && Array.isArray(entry.authorList)) {
        for (const author of entry.authorList) {
          if (typeof author === 'string' && author.trim().length > 0) {
            authors.push(author.trim());
          }
        }
      } else if (entry.authors !== undefined && Array.isArray(entry.authors)) {
        for (const author of entry.authors) {
          if (typeof author === 'string' && author.trim().length > 0) {
            authors.push(author.trim());
          }
        }
      } else if (entry.author !== undefined && entry.author.trim().length > 0) {
        const parts: string[] = entry.author.split(',');
        for (const part of parts) {
          if (part.trim().length > 0) {
            authors.push(part.trim());
          }
        }
      }
      const modId: string = entry.modid !== undefined
        ? entry.modid
        : (entry.modId !== undefined ? entry.modId : '');
      const meta: ZipModMetadata = {
        modId: modId,
        displayName: entry.name !== undefined ? entry.name : '',
        version: entry.version !== undefined ? entry.version : '',
        description: entry.description !== undefined ? entry.description : '',
        authors: authors,
        loader: ModLoaderType.FORGE
      };
      return meta;
    }
    return undefined;
  }

  private static finalizeMetadata(
    found: ZipModMetadata | undefined,
    fileName: string
  ): ZipModMetadata {
    const fallbackId: string = ZipMetadataReader.deriveFallbackId(fileName);
    const modId: string = found !== undefined && found.modId.trim().length > 0
      ? found.modId.trim()
      : fallbackId;
    const displayName: string = found !== undefined && found.displayName.trim().length > 0
      ? found.displayName.trim()
      : modId;
    const version: string = found !== undefined ? found.version.trim() : '';
    const description: string = found !== undefined ? found.description.trim() : '';
    const loader: ModLoaderType = found !== undefined ? found.loader : ModLoaderType.UNKNOWN;
    const authors: string[] = found !== undefined ? found.authors : [];
    const meta: ZipModMetadata = {
      modId: modId,
      displayName: displayName,
      version: version,
      description: description,
      authors: authors,
      loader: loader
    };
    return meta;
  }

  private static deriveFallbackId(fileName: string): string {
    let name: string = fileName;
    const lower: string = name.toLowerCase();
    if (lower.endsWith('.jar.disabled')) {
      name = name.substring(0, name.length - 13);
    } else if (lower.endsWith('.jar')) {
      name = name.substring(0, name.length - 4);
    } else if (lower.endsWith('.mrpack')) {
      name = name.substring(0, name.length - 7);
    }
    return name.length > 0 ? name : fileName;
  }

  private static readDependency(dependencies: Record<string, string>, key: string): string {
    const value: string = dependencies[key];
    return typeof value === 'string' ? value : '';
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
