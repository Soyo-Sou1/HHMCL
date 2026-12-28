#!/usr/bin/env node
/**
 * Sync signed OpenJDK native libraries into HMCL-Harmony HSP modules.
 *
 * Downloads the matching OHOS ARM64 OpenJDK runtime archive (domestic mirror
 * first, GitHub release as fallback), verifies its size + SHA-256, extracts
 * every ELF .so from the archive, flattens them into
 *   runtime_jdk<major>/libs/arm64-v8a/
 * and atomically replaces the previous set so Hvigor can sign it into
 * runtime_jdk<major>-default-signed.hsp.
 *
 * Usage:
 *   node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 25
 *   node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 17,21,25
 *
 * Options:
 *   --versions <list>  Comma/space separated JDK majors (17, 21, 25).
 *                      Defaults to all supported versions.
 *   --cache <dir>      Archive cache directory (default: tools/.cache/jdk-hsp).
 *   -h, --help         Show this help.
 */

import { createHash } from 'node:crypto';
import {
  closeSync,
  createReadStream,
  createWriteStream,
  existsSync,
  fstatSync,
  mkdirSync,
  openSync,
  readSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync
} from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { crc32, inflateRawSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(SCRIPT_DIR, '..');
const DEFAULT_CACHE_DIR = join(SCRIPT_DIR, '.cache', 'jdk-hsp');

const MIRROR_BASE = 'https://amcl.lovedhy.cn/runtimes/packages/';
const GITHUB_BASE =
  'https://github.com/LZZLHY/mc-ohos-resources/releases/download/ohos-runtimes/';

// Keep this catalog in sync with hmcl_core/.../JavaRuntimeInstaller.ets.
const CATALOG = new Map([
  [17, {
    fileName: 'jdk17-ohos-20261027-code1.zip',
    sizeBytes: 187472573,
    sha256: '6f8503d4d85c0bc8228b979a6a5827ad8a3960ad0a231384e76531ca0576f6cf',
    minecraftScope: 'Minecraft 1.17 ~ 1.20.4'
  }],
  [21, {
    fileName: 'jdk21-ohos-20261027-code2.zip',
    sizeBytes: 200497110,
    sha256: 'a9765c3c8779f696f5d37a112108e3ae760a3b123d781640dcd29126e66c66ce',
    minecraftScope: 'Minecraft 1.20.5 ~ 1.21.x'
  }],
  [25, {
    fileName: 'jdk25-ohos-20261027-code1.zip',
    sizeBytes: 209731156,
    sha256: '4a80ab45c7ff879d8c80ff5c8179d27a487de688649acd67ccc9e76bd0d857cd',
    minecraftScope: 'Minecraft 26.4.1+'
  }]
]);

const DOWNLOAD_TIMEOUT_MS = 20 * 60 * 1000;
const ZIP64_EXTRA_ID = 0x0001;
const ZIP64_SENTINEL_32 = 0xFFFFFFFF;
const ZIP64_SENTINEL_16 = 0xFFFF;

function printUsage() {
  console.log([
    '用法:',
    '  node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 25',
    '  node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 17,21,25',
    '',
    '选项:',
    '  --versions <list>  要同步的 JDK 主版本，逗号或空格分隔；默认 17,21,25',
    '  --cache <dir>      归档缓存目录；默认 tools/.cache/jdk-hsp',
    '  -h, --help         显示本帮助',
    '',
    '说明:',
    '  - 国内镜像失败时自动回退到 GitHub Release。',
    '  - 仅提取 ELF .so 并扁平化到 runtime_jdk<major>/libs/arm64-v8a/。',
    '  - lib/modules、conf 等纯数据仍由启动器下载到沙盒。',
    '  - Windows 上如遇证书链错误，请使用 node --use-system-ca。'
  ].join('\n'));
}

function parseVersionList(raw) {
  if (raw.trim().toLowerCase() === 'all') {
    return Array.from(CATALOG.keys()).sort((a, b) => a - b);
  }
  const versions = [];
  for (const token of raw.split(/[,\s]+/)) {
    if (token.length === 0) {
      continue;
    }
    const version = Number(token);
    if (!Number.isInteger(version) || !CATALOG.has(version)) {
      throw new Error(
        `不支持的 JDK 版本 "${token}"；可用版本: ${Array.from(CATALOG.keys()).join(', ')}`
      );
    }
    if (!versions.includes(version)) {
      versions.push(version);
    }
  }
  if (versions.length === 0) {
    throw new Error('--versions 不能为空');
  }
  return versions.sort((a, b) => a - b);
}

function parseArgs(argv) {
  let rawVersions = '';
  let cacheDir = DEFAULT_CACHE_DIR;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      return { help: true };
    }
    if (arg === '--versions' || arg.startsWith('--versions=')) {
      if (arg === '--versions') {
        if (i + 1 >= argv.length) {
          throw new Error('--versions 需要一个值，例如 --versions 25');
        }
        rawVersions = argv[++i];
      } else {
        rawVersions = arg.slice('--versions='.length);
      }
      continue;
    }
    if (arg === '--cache' || arg.startsWith('--cache=')) {
      let value = '';
      if (arg === '--cache') {
        if (i + 1 >= argv.length) {
          throw new Error('--cache 需要一个目录');
        }
        value = argv[++i];
      } else {
        value = arg.slice('--cache='.length);
      }
      if (value.length === 0) {
        throw new Error('--cache 不能为空');
      }
      cacheDir = resolve(value);
      continue;
    }
    throw new Error(`未知参数: ${arg}`);
  }

  let versions;
  if (rawVersions.trim().length === 0) {
    versions = Array.from(CATALOG.keys()).sort((a, b) => a - b);
    console.log(`未指定 --versions，默认同步全部版本: ${versions.join(', ')}`);
  } else {
    versions = parseVersionList(rawVersions);
  }
  return { help: false, versions, cacheDir: resolve(cacheDir) };
}

function formatMiB(bytes) {
  return `${(bytes / (1024 * 1024)).toFixed(2)} MiB`;
}

function errorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

// ---------------------------------------------------------------------------
// Archive download, cache and integrity checks
// ---------------------------------------------------------------------------

function sha256File(filePath) {
  return new Promise((resolvePromise, rejectPromise) => {
    const hash = createHash('sha256');
    const stream = createReadStream(filePath);
    stream.on('data', (chunk) => hash.update(chunk));
    stream.on('error', rejectPromise);
    stream.on('end', () => resolvePromise(hash.digest('hex')));
  });
}

async function verifyArchive(filePath, info) {
  if (!existsSync(filePath)) {
    return { ok: false, reason: '缓存文件不存在' };
  }
  const size = statSync(filePath).size;
  if (size !== info.sizeBytes) {
    return { ok: false, reason: `大小不符（期望 ${info.sizeBytes}，实际 ${size}）` };
  }
  const digest = await sha256File(filePath);
  if (digest !== info.sha256) {
    return { ok: false, reason: `SHA-256 不符（实际 ${digest}）` };
  }
  return { ok: true, reason: '' };
}

async function downloadWithProgress(url, destPath, info) {
  const partPath = `${destPath}.part`;
  rmSync(partPath, { force: true });

  console.log(`    GET ${url}`);
  const response = await fetch(url, {
    redirect: 'follow',
    headers: {
      'Accept': 'application/zip, application/octet-stream, */*',
      'User-Agent': 'HMCL-Harmony-JDK-HSP-Sync/1.0'
    },
    signal: AbortSignal.timeout(DOWNLOAD_TIMEOUT_MS)
  });
  if (!response.ok || response.body === null) {
    throw new Error(`HTTP ${response.status} ${response.statusText}`);
  }
  const declared = Number(response.headers.get('content-length') || '0');
  if (declared > 0 && declared !== info.sizeBytes) {
    throw new Error(`HTTP Content-Length ${declared} 与期望大小 ${info.sizeBytes} 不符`);
  }

  let received = 0;
  let lastPrint = 0;
  const progress = new Transform({
    transform(chunk, _encoding, callback) {
      received += chunk.length;
      const now = Date.now();
      if (now - lastPrint >= 1500 || received === info.sizeBytes) {
        lastPrint = now;
        const percent = Math.min(100, Math.floor(received * 100 / info.sizeBytes));
        process.stdout.write(
          `\r    ${percent}%  ${formatMiB(received)} / ${formatMiB(info.sizeBytes)} (${received} B)   `
        );
      }
      callback(null, chunk);
    }
  });

  try {
    await pipeline(Readable.fromWeb(response.body), progress, createWriteStream(partPath));
  } catch (error) {
    rmSync(partPath, { force: true });
    throw error;
  }
  process.stdout.write('\n');
  if (received !== info.sizeBytes) {
    rmSync(partPath, { force: true });
    throw new Error(`下载字节数不符（期望 ${info.sizeBytes}，实际 ${received}）`);
  }
  if (existsSync(destPath)) {
    rmSync(destPath, { force: true });
  }
  renameSync(partPath, destPath);
  console.log(`    下载完成: ${destPath}`);
}

async function ensureArchive(version, info, cacheDir) {
  const archivePath = join(cacheDir, info.fileName);
  if (existsSync(archivePath)) {
    console.log(`[JDK ${version}] 检查缓存归档 ${info.fileName}`);
    const cached = await verifyArchive(archivePath, info);
    if (cached.ok) {
      console.log('    缓存校验通过，跳过下载');
      return archivePath;
    }
    console.log(`    缓存无效（${cached.reason}），重新下载`);
    rmSync(archivePath, { force: true });
  } else {
    console.log(`[JDK ${version}] 缓存中没有 ${info.fileName}`);
  }

  const sources = [
    { name: '国内镜像', base: MIRROR_BASE },
    { name: 'GitHub 回退', base: GITHUB_BASE }
  ];
  const errors = [];
  for (const source of sources) {
    console.log(`[JDK ${version}] 从${source.name}下载 ${info.fileName}（${formatMiB(info.sizeBytes)}）`);
    try {
      await downloadWithProgress(source.base + info.fileName, archivePath, info);
      const checked = await verifyArchive(archivePath, info);
      if (!checked.ok) {
        throw new Error(checked.reason);
      }
      console.log(`[JDK ${version}] 归档大小与 SHA-256 校验通过`);
      return archivePath;
    } catch (error) {
      rmSync(archivePath, { force: true });
      rmSync(`${archivePath}.part`, { force: true });
      const message = errorMessage(error);
      errors.push(`${source.name}: ${message}`);
      console.warn(`[JDK ${version}] ${source.name}失败: ${message}`);
    }
  }
  throw new Error(
    `JDK ${version} 归档下载失败：${errors.join(' | ')}。` +
    ' 如果错误是 TLS/证书链，请确认使用 node --use-system-ca 运行本脚本。'
  );
}

// ---------------------------------------------------------------------------
// Minimal ZIP reader (central directory + stored/deflated entries, ZIP64)
// ---------------------------------------------------------------------------

function readFully(fd, buffer, length, position) {
  let offset = 0;
  while (offset < length) {
    const n = readSync(fd, buffer, offset, length - offset, position + offset);
    if (n <= 0) {
      throw new Error(`无法读取 ZIP 数据（offset=${position + offset}）`);
    }
    offset += n;
  }
}

function readEndOfCentralDirectory(fd, fileSize) {
  const tailLength = Math.min(fileSize, ZIP64_SENTINEL_16 + 22);
  const tail = Buffer.alloc(tailLength);
  const tailOffset = fileSize - tailLength;
  readFully(fd, tail, tailLength, tailOffset);

  let eocdPosition = -1;
  for (let i = tailLength - 22; i >= 0; i--) {
    if (tail.readUInt32LE(i) !== 0x06054b50) {
      continue;
    }
    const commentLength = tail.readUInt16LE(i + 20);
    if (i + 22 + commentLength === tailLength) {
      eocdPosition = i;
      break;
    }
  }
  if (eocdPosition < 0) {
    throw new Error('不是有效的 ZIP：找不到中央目录结尾记录（EOCD）');
  }

  const diskNumber = tail.readUInt16LE(eocdPosition + 4);
  const centralDisk = tail.readUInt16LE(eocdPosition + 6);
  if (diskNumber !== 0 && diskNumber !== ZIP64_SENTINEL_16) {
    throw new Error('不支持分卷 ZIP');
  }
  if (centralDisk !== 0 && centralDisk !== ZIP64_SENTINEL_16) {
    throw new Error('不支持分卷 ZIP');
  }

  let entryCount = tail.readUInt16LE(eocdPosition + 10);
  let centralSize = tail.readUInt32LE(eocdPosition + 12);
  let centralOffset = tail.readUInt32LE(eocdPosition + 16);
  const absoluteEocd = tailOffset + eocdPosition;

  const needsZip64 = entryCount === ZIP64_SENTINEL_16 ||
    centralSize === ZIP64_SENTINEL_32 || centralOffset === ZIP64_SENTINEL_32;
  if (needsZip64) {
    if (absoluteEocd < 20) {
      throw new Error('ZIP64 locator 缺失');
    }
    const locator = Buffer.alloc(20);
    readFully(fd, locator, 20, absoluteEocd - 20);
    if (locator.readUInt32LE(0) !== 0x07064b50) {
      throw new Error('ZIP64 locator 无效');
    }
    const zip64EocdOffset = Number(locator.readBigUInt64LE(8));
    const zip64Eocd = Buffer.alloc(56);
    readFully(fd, zip64Eocd, 56, zip64EocdOffset);
    if (zip64Eocd.readUInt32LE(0) !== 0x06064b50) {
      throw new Error('ZIP64 EOCD 无效');
    }
    entryCount = Number(zip64Eocd.readBigUInt64LE(32));
    centralSize = Number(zip64Eocd.readBigUInt64LE(40));
    centralOffset = Number(zip64Eocd.readBigUInt64LE(48));
  }

  if (!Number.isSafeInteger(entryCount) || !Number.isSafeInteger(centralSize) ||
    !Number.isSafeInteger(centralOffset)) {
    throw new Error('ZIP 中央目录大小超出安全整数范围');
  }
  return { entryCount, centralSize, centralOffset };
}

function applyZip64Extra(entry, extra) {
  let p = 0;
  while (p + 4 <= extra.length) {
    const id = extra.readUInt16LE(p);
    const length = extra.readUInt16LE(p + 2);
    const bodyStart = p + 4;
    const bodyEnd = bodyStart + length;
    if (bodyEnd > extra.length) {
      throw new Error(`ZIP extra 字段截断: ${entry.name}`);
    }
    if (id === ZIP64_EXTRA_ID) {
      let q = bodyStart;
      if (entry.uncompressedSize === ZIP64_SENTINEL_32) {
        if (q + 8 > bodyEnd) {
          throw new Error(`ZIP64 extra 缺少 uncompressed size: ${entry.name}`);
        }
        entry.uncompressedSize = Number(extra.readBigUInt64LE(q));
        q += 8;
      }
      if (entry.compressedSize === ZIP64_SENTINEL_32) {
        if (q + 8 > bodyEnd) {
          throw new Error(`ZIP64 extra 缺少 compressed size: ${entry.name}`);
        }
        entry.compressedSize = Number(extra.readBigUInt64LE(q));
        q += 8;
      }
      if (entry.localHeaderOffset === ZIP64_SENTINEL_32) {
        if (q + 8 > bodyEnd) {
          throw new Error(`ZIP64 extra 缺少 local header offset: ${entry.name}`);
        }
        entry.localHeaderOffset = Number(extra.readBigUInt64LE(q));
        q += 8;
      }
      break;
    }
    p = bodyEnd;
  }
  for (const field of ['uncompressedSize', 'compressedSize', 'localHeaderOffset']) {
    if (!Number.isSafeInteger(entry[field])) {
      throw new Error(`ZIP 条目 ${field} 超出安全整数范围: ${entry.name}`);
    }
  }
  if (entry.uncompressedSize === ZIP64_SENTINEL_32 || entry.compressedSize === ZIP64_SENTINEL_32 ||
    entry.localHeaderOffset === ZIP64_SENTINEL_32) {
    throw new Error(`ZIP64 extra 未能解析必要字段: ${entry.name}`);
  }
}

function readCentralDirectory(fd, eocd) {
  const central = Buffer.alloc(eocd.centralSize);
  readFully(fd, central, eocd.centralSize, eocd.centralOffset);
  const entries = [];
  let p = 0;
  for (let index = 0; index < eocd.entryCount; index++) {
    if (p + 46 > central.length || central.readUInt32LE(p) !== 0x02014b50) {
      throw new Error(`ZIP 中央目录条目无效（index=${index}）`);
    }
    const nameLength = central.readUInt16LE(p + 28);
    const extraLength = central.readUInt16LE(p + 30);
    const commentLength = central.readUInt16LE(p + 32);
    const nameStart = p + 46;
    const extraStart = nameStart + nameLength;
    const next = extraStart + extraLength + commentLength;
    if (next > central.length) {
      throw new Error(`ZIP 中央目录条目截断（index=${index}）`);
    }

    const entry = {
      index,
      name: central.subarray(nameStart, extraStart).toString('utf8').replace(/\\/g, '/'),
      flags: central.readUInt16LE(p + 8),
      method: central.readUInt16LE(p + 10),
      crc32: central.readUInt32LE(p + 16),
      compressedSize: central.readUInt32LE(p + 20),
      uncompressedSize: central.readUInt32LE(p + 24),
      externalAttributes: central.readUInt32LE(p + 38),
      localHeaderOffset: central.readUInt32LE(p + 42)
    };
    const extra = central.subarray(extraStart, extraStart + extraLength);
    if (entry.uncompressedSize === ZIP64_SENTINEL_32 ||
      entry.compressedSize === ZIP64_SENTINEL_32 ||
      entry.localHeaderOffset === ZIP64_SENTINEL_32) {
      applyZip64Extra(entry, extra);
    }
    entries.push(entry);
    p = next;
  }
  return entries;
}

function readZipEntries(fd) {
  const fileSize = fstatSync(fd).size;
  const eocd = readEndOfCentralDirectory(fd, fileSize);
  return readCentralDirectory(fd, eocd);
}

function isSymlinkEntry(entry) {
  const unixMode = (entry.externalAttributes >>> 16) & 0xFFFF;
  return (unixMode & 0xF000) === 0xA000;
}

function isElfBuffer(buffer) {
  return buffer.length >= 4 &&
    buffer[0] === 0x7F && buffer[1] === 0x45 && buffer[2] === 0x4C && buffer[3] === 0x46;
}

function extractEntryData(fd, entry) {
  if ((entry.flags & 0x0001) !== 0) {
    throw new Error(`不支持加密 ZIP 条目: ${entry.name}`);
  }
  const localHeader = Buffer.alloc(30);
  readFully(fd, localHeader, 30, entry.localHeaderOffset);
  if (localHeader.readUInt32LE(0) !== 0x04034b50) {
    throw new Error(`ZIP local header 无效: ${entry.name}`);
  }
  const localNameLength = localHeader.readUInt16LE(26);
  const localExtraLength = localHeader.readUInt16LE(28);
  const dataOffset = entry.localHeaderOffset + 30 + localNameLength + localExtraLength;

  const compressed = Buffer.alloc(entry.compressedSize);
  readFully(fd, compressed, entry.compressedSize, dataOffset);
  let data;
  if (entry.method === 0) {
    data = compressed;
  } else if (entry.method === 8) {
    data = inflateRawSync(compressed);
  } else {
    throw new Error(
      `不支持的 ZIP 压缩方法 ${entry.method}: ${entry.name}`
    );
  }
  if (data.length !== entry.uncompressedSize) {
    throw new Error(
      `ZIP 解压大小不符: ${entry.name}（期望 ${entry.uncompressedSize}，实际 ${data.length}）`
    );
  }
  const actualCrc = crc32(data) >>> 0;
  if (actualCrc !== entry.crc32) {
    throw new Error(`ZIP CRC32 校验失败: ${entry.name}`);
  }
  return data;
}

// Prefer the canonical lib/server native library, then top-level lib/, then
// the shortest path. This picks the real main file when an archive contains
// duplicate basenames (for example a convenience symlink and a real file).
function entryPriority(name) {
  let score = 0;
  if (name.includes('lib/server/')) {
    score += 100;
  }
  if (name.startsWith('lib/') || name.includes('/lib/')) {
    score += 20;
  }
  if (name.startsWith('lib/server/')) {
    score += 30;
  }
  if (name.includes('/demo/') || name.includes('/sample/')) {
    score -= 100;
  }
  score -= name.split('/').length;
  return score;
}

function extractAllSoToStaging(fd, entries, stagingDir) {
  const soEntries = entries.filter((entry) =>
    !entry.name.endsWith('/') && basename(entry.name).endsWith('.so')
  );
  const candidates = new Map();
  let symlinkCount = 0;
  let nonElfCount = 0;
  let duplicateGroupCount = 0;
  let differingDuplicateGroupCount = 0;

  for (const entry of soEntries) {
    if (isSymlinkEntry(entry)) {
      symlinkCount++;
      continue;
    }
    let data;
    try {
      data = extractEntryData(fd, entry);
    } catch (error) {
      throw new Error(`解压失败 (${entry.name}): ${errorMessage(error)}`);
    }
    if (!isElfBuffer(data)) {
      nonElfCount++;
      continue;
    }
    const libName = basename(entry.name);
    const candidate = {
      libName,
      entryName: entry.name,
      priority: entryPriority(entry.name),
      uncompressedSize: entry.uncompressedSize,
      crc32: entry.crc32,
      data
    };
    if (!candidates.has(libName)) {
      candidates.set(libName, []);
    }
    candidates.get(libName).push(candidate);
  }

  const chosen = new Map();
  for (const [libName, list] of candidates) {
    list.sort((a, b) => b.priority - a.priority || a.entryName.length - b.entryName.length);
    chosen.set(libName, list[0]);
    if (list.length > 1) {
      duplicateGroupCount++;
      const signatures = new Set(list.map((item) => `${item.uncompressedSize}:${item.crc32}`));
      if (signatures.size > 1) {
        differingDuplicateGroupCount++;
      }
    }
  }

  let totalBytes = 0;
  for (const [libName, candidate] of chosen) {
    writeFileSync(join(stagingDir, libName), candidate.data);
    totalBytes += candidate.data.length;
  }

  return {
    soEntryCount: soEntries.length,
    extractedCount: chosen.size,
    totalBytes,
    hasLibJvm: chosen.has('libjvm.so'),
    hasLibJli: chosen.has('libjli.so'),
    symlinkCount,
    nonElfCount,
    duplicateGroupCount,
    differingDuplicateGroupCount
  };
}

// ---------------------------------------------------------------------------
// HSP target replacement
// ---------------------------------------------------------------------------

function replaceDirectoryAtomically(stagingDir, targetDir) {
  mkdirSync(dirname(targetDir), { recursive: true });
  const backupDir = join(
    dirname(targetDir),
    `.previous-${basename(targetDir)}-${process.pid}-${Date.now()}`
  );
  let hadExisting = false;
  if (existsSync(targetDir)) {
    renameSync(targetDir, backupDir);
    hadExisting = true;
  }
  try {
    renameSync(stagingDir, targetDir);
  } catch (error) {
    if (hadExisting && !existsSync(targetDir) && existsSync(backupDir)) {
      renameSync(backupDir, targetDir);
    }
    throw error;
  }
  if (hadExisting) {
    rmSync(backupDir, { recursive: true, force: true });
  }
}

async function syncVersion(version, info, cacheDir) {
  const moduleDir = join(REPO_ROOT, `runtime_jdk${version}`);
  if (!existsSync(join(moduleDir, 'src', 'main', 'module.json5'))) {
    throw new Error(
      `找不到 HSP 模块 runtime_jdk${version}（${moduleDir}）；请确认工程目录正确`
    );
  }
  const archivePath = await ensureArchive(version, info, cacheDir);
  const libsDir = join(moduleDir, 'libs');
  const targetDir = join(libsDir, 'arm64-v8a');
  const stagingDir = join(libsDir, `.staging-arm64-v8a-${process.pid}-${Date.now()}`);
  mkdirSync(libsDir, { recursive: true });
  rmSync(stagingDir, { recursive: true, force: true });
  mkdirSync(stagingDir, { recursive: true });

  let fd = -1;
  try {
    fd = openSync(archivePath, 'r');
    const entries = readZipEntries(fd);
    const result = extractAllSoToStaging(fd, entries, stagingDir);
    if (!result.hasLibJvm) {
      throw new Error(
        `runtime_jdk${version} 归档中没有找到 ELF libjvm.so；归档内容可能不符合 OHOS OpenJDK 布局`
      );
    }
    replaceDirectoryAtomically(stagingDir, targetDir);

    console.log('');
    console.log(
      `[runtime_jdk${version}] 提取 .so 数量: ${result.extractedCount} 个，总大小: ` +
      `${formatMiB(result.totalBytes)} (${result.totalBytes} 字节)`
    );
    console.log(
      `  libjvm.so: ${result.hasLibJvm ? '已包含' : '缺失'}；` +
      `libjli.so: ${result.hasLibJli ? '已包含' : '未包含'}`
    );
    if (result.symlinkCount > 0) {
      console.log(`  跳过软链接 .so 条目: ${result.symlinkCount} 个`);
    }
    if (result.nonElfCount > 0) {
      console.log(`  跳过非 ELF 条目: ${result.nonElfCount} 个`);
    }
    if (result.duplicateGroupCount > 0) {
      console.log(
        `  合并重复名称: ${result.duplicateGroupCount} 组（优先保留 lib/server 与顶层主文件` +
        (result.differingDuplicateGroupCount > 0
          ? `；其中 ${result.differingDuplicateGroupCount} 组内容不同`
          : '') + '）'
      );
    }
    console.log(`  输出目录: ${targetDir}`);
    return {
      version,
      extractedCount: result.extractedCount,
      totalBytes: result.totalBytes,
      targetDir
    };
  } finally {
    if (fd >= 0) {
      closeSync(fd);
    }
    rmSync(stagingDir, { recursive: true, force: true });
  }
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  if (options.help) {
    printUsage();
    return;
  }
  mkdirSync(options.cacheDir, { recursive: true });
  console.log(`[HHMCL] JDK HSP 原生库同步`);
  console.log(`  工程根目录: ${REPO_ROOT}`);
  console.log(`  归档缓存: ${options.cacheDir}`);
  console.log(`  目标版本: ${options.versions.join(', ')}`);
  console.log('');

  const summaries = [];
  for (const version of options.versions) {
    const info = CATALOG.get(version);
    console.log(`========== runtime_jdk${version} (${info.minecraftScope}) ==========`);
    const summary = await syncVersion(version, info, options.cacheDir);
    summaries.push(summary);
  }

  console.log('');
  console.log(`[HHMCL] 同步完成，共处理 ${summaries.length} 个 HSP 模块：`);
  for (const summary of summaries) {
    console.log(
      `  runtime_jdk${summary.version}: ${summary.extractedCount} 个 .so，` +
      `${formatMiB(summary.totalBytes)}`
    );
  }
  console.log(
    `下一步: 在 ${REPO_ROOT} 运行 hvigorw assembleHsp assembleHap ` +
    '--mode module -p product=default -p buildMode=debug --no-daemon，' +
    '并确保 DevEco Studio 已开启 Deploy Multi Hap/Hsp。'
  );
}

main().catch((error) => {
  console.error('');
  console.error(`[HHMCL] 同步失败: ${errorMessage(error)}`);
  if (error instanceof Error && error.stack) {
    console.error(error.stack);
  }
  process.exitCode = 1;
});
