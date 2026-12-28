#!/usr/bin/env node
/**
 * Sync signed OHOS ARM64 game native libraries into the entry HAP.
 *
 * The 19 files below are the exact enumerated list for Phase 2.2C-1
 * (JNA 3 + LWJGL 9 + SDL3 1 + render backend 6). The three shared libraries
 * libc++_shared.so, libfreetype.so and libfontconfig.so are intentionally NOT
 * synced here because they already ship in runtime_jdk25/libs/arm64-v8a.
 *
 * Usage:
 *   node --use-system-ca tools/sync_game_native_libs.mjs
 *   node --use-system-ca tools/sync_game_native_libs.mjs --force
 *
 * Each file is downloaded into tools/.cache/game-natives/, validated as an
 * ELF64 little-endian AArch64 shared object (e_machine == 0xB7), then copied
 * atomically to entry/libs/arm64-v8a/ so Hvigor packages and signs it into
 * entry-default-signed.hap.
 */

import {
  closeSync,
  copyFileSync,
  createWriteStream,
  existsSync,
  mkdirSync,
  openSync,
  readSync,
  renameSync,
  rmSync,
  statSync
} from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(SCRIPT_DIR, '..');
const CACHE_DIR = join(SCRIPT_DIR, '.cache', 'game-natives');
const TARGET_DIR = join(REPO_ROOT, 'entry', 'libs', 'arm64-v8a');

const UPSTREAM_PATH = 'MyApplication/entry/libs/arm64-v8a/';
const SOURCES = [
  {
    name: 'GitHub raw',
    base: 'https://raw.githubusercontent.com/LZZLHY/amcl/main/' + UPSTREAM_PATH
  },
  {
    name: 'gh-proxy',
    base: 'https://gh-proxy.com/https://raw.githubusercontent.com/LZZLHY/amcl/main/' + UPSTREAM_PATH
  },
  {
    name: 'jsDelivr',
    base: 'https://cdn.jsdelivr.net/gh/LZZLHY/amcl@main/' + UPSTREAM_PATH
  }
];

// Exact enumerated list. The task text calls this "18" but enumerates 19
// distinct filenames; every enumerated file is required and synced.
const GAME_NATIVE_LIBS = [
  // JNA
  'libjnidispatch.so',
  'libjnidispatch_v6.so',
  'libjnidispatch_v5.so',
  // LWJGL 3.4.3-mojang
  'liblwjgl.so',
  'liblwjgl_opengl.so',
  'liblwjgl_opengles.so',
  'liblwjgl_stb.so',
  'liblwjgl_tinyfd.so',
  'liblwjgl_vma.so',
  'libamcl_lwjgl_jemalloc.so',
  'libshaderc.so',
  'libspirv-cross.so',
  // SDL3
  'libSDL3.so',
  // Render backends
  'libgl4es.so',
  'libEGL_mesa.so',
  'libgallium.so',
  'libglapi.so',
  'libdrm.so',
  'libexpat.so'
];

const FETCH_TIMEOUT_MS = 5 * 60 * 1000;
const ELF_MAGIC = [0x7F, 0x45, 0x4C, 0x46];
const EM_AARCH64 = 0xB7;

function printUsage() {
  console.log([
    '用法:',
    '  node --use-system-ca tools/sync_game_native_libs.mjs',
    '  node --use-system-ca tools/sync_game_native_libs.mjs --force',
    '',
    '选项:',
    '  --force      忽略本地缓存，从三个上游源重新下载',
    '  -h, --help   显示本帮助',
    '',
    '将同步 ' + GAME_NATIVE_LIBS.length + ' 个 OHOS ARM64 游戏原生 .so 到:',
    '  ' + TARGET_DIR,
    '',
    '缓存目录: ' + CACHE_DIR,
    'Windows 如遇证书链错误，请使用 node --use-system-ca 运行。'
  ].join('\n'));
}

function parseArgs(argv) {
  let force = false;
  for (const arg of argv) {
    if (arg === '-h' || arg === '--help') {
      return { help: true, force: false };
    }
    if (arg === '--force') {
      force = true;
      continue;
    }
    throw new Error(`未知参数: ${arg}`);
  }
  return { help: false, force };
}

function formatMiB(bytes) {
  return `${(bytes / (1024 * 1024)).toFixed(2)} MiB`;
}

function errorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

function removeQuietly(filePath) {
  try {
    rmSync(filePath, { force: true });
  } catch {
    // Best-effort cleanup only.
  }
}

function replaceFile(sourcePath, targetPath) {
  try {
    // rename(2) / MoveFileExW(REPLACE_EXISTING) publishes the fully written
    // temp file atomically, replacing an older copy in one operation.
    renameSync(sourcePath, targetPath);
    return;
  } catch (error) {
    const code = error instanceof Error && 'code' in error ? String(error.code) : '';
    if (!existsSync(targetPath) || (code !== 'EEXIST' && code !== 'EPERM' && code !== 'EACCES')) {
      throw error;
    }
    // Windows fallback for filesystems that refuse rename-over-existing.
    rmSync(targetPath, { force: true });
    renameSync(sourcePath, targetPath);
  }
}

/**
 * Validate ELF magic, ELF64 little-endian class, and AArch64 e_machine.
 * Returns an object instead of throwing so callers can distinguish a bad
 * download from an I/O failure.
 */
function validateElf(filePath) {
  let fd = -1;
  try {
    fd = openSync(filePath, 'r');
    const header = Buffer.alloc(64);
    const got = readSync(fd, header, 0, header.length, 0);
    if (got < 20) {
      return { ok: false, reason: `文件过短（${got} 字节，无法读取 ELF 头）`, machine: 0 };
    }
    for (let i = 0; i < ELF_MAGIC.length; i++) {
      if (header[i] !== ELF_MAGIC[i]) {
        return { ok: false, reason: 'ELF 魔数不符（期望 7F 45 4C 46）', machine: 0 };
      }
    }
    const elfClass = header[4];
    const elfData = header[5];
    const machine = elfData === 2 ? header.readUInt16BE(18) : header.readUInt16LE(18);
    if (elfClass !== 2) {
      return { ok: false, reason: `不是 ELF64（e_ident[EI_CLASS]=${elfClass}）`, machine };
    }
    if (elfData !== 1) {
      return { ok: false, reason: `不是小端 ELF（e_ident[EI_DATA]=${elfData}）`, machine };
    }
    if (machine !== EM_AARCH64) {
      return {
        ok: false,
        reason: `e_machine=0x${machine.toString(16)}，期望 0xB7（AArch64）`,
        machine
      };
    }
    return { ok: true, reason: '', machine };
  } catch (error) {
    return { ok: false, reason: `读取 ELF 头失败: ${errorMessage(error)}`, machine: 0 };
  } finally {
    if (fd >= 0) {
      closeSync(fd);
    }
  }
}

async function downloadToFile(url, partPath) {
  removeQuietly(partPath);
  const response = await fetch(url, {
    redirect: 'follow',
    headers: {
      'Accept': 'application/octet-stream, application/zip, */*',
      'User-Agent': 'HMCL-Harmony-Game-Native-Sync/1.0'
    },
    signal: AbortSignal.timeout(FETCH_TIMEOUT_MS)
  });
  if (!response.ok || response.body === null) {
    throw new Error(`HTTP ${response.status} ${response.statusText}`);
  }
  const declaredLength = response.headers.get('content-length');
  let received = 0;
  let lastPrint = 0;
  const meter = new Transform({
    transform(chunk, _encoding, callback) {
      received += chunk.length;
      const now = Date.now();
      if (now - lastPrint >= 1500) {
        lastPrint = now;
        const declared = declaredLength ? ' / ' + formatMiB(Number(declaredLength)) : '';
        process.stdout.write(
          `\r    ${formatMiB(received)}${declared} (${received} B)   `
        );
      }
      callback(null, chunk);
    }
  });
  try {
    await pipeline(Readable.fromWeb(response.body), meter, createWriteStream(partPath));
  } catch (error) {
    removeQuietly(partPath);
    throw error;
  }
  process.stdout.write('\n');
  if (received === 0) {
    removeQuietly(partPath);
    throw new Error('服务器返回空文件');
  }
  return received;
}

async function fetchOneLibrary(fileName) {
  const cachePath = join(CACHE_DIR, fileName);
  const partPath = join(CACHE_DIR, `.${fileName}.${process.pid}.part`);
  const failures = [];
  for (const source of SOURCES) {
    const url = source.base + fileName;
    console.log(`    下载源 ${source.name}: ${url}`);
    try {
      const bytes = await downloadToFile(url, partPath);
      const check = validateElf(partPath);
      if (!check.ok) {
        throw new Error(`校验失败: ${check.reason}`);
      }
      replaceFile(partPath, cachePath);
      console.log(
        `    来自 ${source.name}，${bytes} 字节，ELF64 LE AArch64（e_machine=0xB7）校验通过`
      );
      return { cachePath, bytes, source: source.name };
    } catch (error) {
      removeQuietly(partPath);
      const message = errorMessage(error);
      failures.push(`${source.name}: ${message}`);
      console.warn(`    ${source.name} 失败: ${message}`);
    }
  }
  throw new Error(
    `${fileName} 三个上游源均失败：${failures.join(' | ')}。` +
    ' 如为 TLS/证书链错误，请使用 node --use-system-ca 运行。'
  );
}

function copyToTargetAtomically(sourcePath, fileName) {
  mkdirSync(TARGET_DIR, { recursive: true });
  const targetPath = join(TARGET_DIR, fileName);
  const tempPath = join(TARGET_DIR, `.${fileName}.${process.pid}.tmp`);
  removeQuietly(tempPath);
  try {
    copyFileSync(sourcePath, tempPath);
    // Validate the exact bytes that will be published to entry/libs.
    const check = validateElf(tempPath);
    if (!check.ok) {
      throw new Error(`写入前校验失败: ${check.reason}`);
    }
    const sourceBytes = statSync(sourcePath).size;
    const targetBytes = statSync(tempPath).size;
    if (sourceBytes !== targetBytes) {
      throw new Error(`原子写入大小不一致（源 ${sourceBytes}，临时 ${targetBytes}）`);
    }
    replaceFile(tempPath, targetPath);
    return statSync(targetPath).size;
  } finally {
    removeQuietly(tempPath);
  }
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  if (options.help) {
    printUsage();
    return;
  }
  mkdirSync(CACHE_DIR, { recursive: true });
  mkdirSync(TARGET_DIR, { recursive: true });

  console.log('[HHMCL] 同步 Phase 2.2C-1 游戏原生库');
  console.log(`  清单数量: ${GAME_NATIVE_LIBS.length}`);
  console.log(`  本地缓存: ${CACHE_DIR}`);
  console.log(`  输出目录: ${TARGET_DIR}`);
  console.log(`  强制刷新: ${options.force ? '是' : '否（有效缓存会复用）'}`);
  console.log('');

  let successCount = 0;
  let totalBytes = 0;
  const failures = [];
  for (let i = 0; i < GAME_NATIVE_LIBS.length; i++) {
    const fileName = GAME_NATIVE_LIBS[i];
    const cachePath = join(CACHE_DIR, fileName);
    console.log(`[${i + 1}/${GAME_NATIVE_LIBS.length}] ${fileName}`);
    try {
      let cacheValid = false;
      if (!options.force && existsSync(cachePath)) {
        const cached = validateElf(cachePath);
        cacheValid = cached.ok;
        if (cached.ok) {
          console.log(`    复用已校验缓存（${statSync(cachePath).size} 字节）`);
        } else {
          console.log(`    缓存无效（${cached.reason}），重新下载`);
          removeQuietly(cachePath);
        }
      }
      if (!cacheValid) {
        await fetchOneLibrary(fileName);
      }
      const bytes = copyToTargetAtomically(cachePath, fileName);
      totalBytes += bytes;
      successCount++;
      console.log(`    -> 已原子写入 ${join(TARGET_DIR, fileName)}，${bytes} 字节`);
    } catch (error) {
      const message = errorMessage(error);
      failures.push(`${fileName}: ${message}`);
      console.error(`    失败: ${message}`);
    }
  }

  console.log('');
  if (failures.length > 0) {
    console.error(
      `[HHMCL] 同步未全部完成：成功 ${successCount}/${GAME_NATIVE_LIBS.length}，失败 ${failures.length} 项`
    );
    for (const failure of failures) {
      console.error('  - ' + failure);
    }
    process.exitCode = 1;
    return;
  }
  console.log(
    `[HHMCL] 同步完成：${successCount}/${GAME_NATIVE_LIBS.length} 个 .so，` +
    `总大小 ${formatMiB(totalBytes)} (${totalBytes} 字节)`
  );
  console.log(`[HHMCL] 输出目录: ${TARGET_DIR}`);
  console.log(`[HHMCL] 下一步在 ${REPO_ROOT} 执行 hvigorw assembleHap 完成 HAP 打包与签名。`);
}

main().catch((error) => {
  console.error('');
  console.error(`[HHMCL] 同步失败: ${errorMessage(error)}`);
  if (error instanceof Error && error.stack) {
    console.error(error.stack);
  }
  process.exitCode = 1;
});
