#!/usr/bin/env node
/**
 * HHMCL MobileGlues sync helper.
 *
 * Only Node.js built-in modules are used. The script never vendors MobileGlues
 * into HHMCL's Git history: it populates the ignored checkout under
 * native_runtime/src/main/cpp/third_party/MobileGlues from the pinned upstream
 * commit and applies the HHMCL patch set from patches/mobileglues/.
 *
 * Usage:
 *   node tools/sync_mobileglues.mjs           # idempotent sync (may use git + network)
 *   node tools/sync_mobileglues.mjs --check   # read-only verification, never modifies anything
 *   node tools/sync_mobileglues.mjs --help
 */

import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  readdirSync
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = resolve(SCRIPT_DIR, '..');

const UPSTREAM_URL = 'https://github.com/LZZLHY/MobileGlues.git';
const UPSTREAM_COMMIT = '7cf33a1d57c529ecfc9fd298c754ff2870b76a7a';
const UPSTREAM_SHORT = '7cf33a1';

const MOBILEGLUES_DIR = join(
  REPO_ROOT, 'native_runtime', 'src', 'main', 'cpp', 'third_party', 'MobileGlues'
);
const PATCH_ROOT = join(REPO_ROOT, 'patches', 'mobileglues');
const PATCH_FILE = join(PATCH_ROOT, 'hhmcl_ohos_framegen_and_egl.patch');
const FILES_DIR = join(PATCH_ROOT, 'files');

const PATCHED_FILES = [
  'MobileGlues-cpp/CMakeLists.txt',
  'MobileGlues-cpp/egl/egl.cpp'
];
const NEW_FILES = [
  'MobileGlues-cpp/gl/ohos_framegen.h',
  'MobileGlues-cpp/gl/ohos_framegen.cpp'
];

const LOG_PREFIX = '[HHMCL/MobileGlues]';

function log(message) {
  console.log(`${LOG_PREFIX} ${message}`);
}

function fail(message) {
  console.error(`${LOG_PREFIX} ERROR: ${message}`);
  process.exitCode = 1;
}

let resolvedGit = null;

function findGit() {
  if (resolvedGit !== null) {
    return resolvedGit;
  }
  const candidates = [];
  if (process.env.GIT_EXE) {
    candidates.push(process.env.GIT_EXE);
  }
  candidates.push('git');
  if (process.platform === 'win32') {
    candidates.push('C:\\Program Files\\Git\\cmd\\git.exe');
    candidates.push('C:\\Program Files\\Git\\bin\\git.exe');
  }
  for (const candidate of candidates) {
    const probe = spawnSync(candidate, ['--version'], {
      encoding: 'utf8', windowsHide: true
    });
    if (probe.status === 0) {
      resolvedGit = candidate;
      return candidate;
    }
  }
  return null;
}

function runGit(args, options = {}) {
  const git = findGit();
  if (!git) {
    throw new Error('未找到 git，请安装 Git 并确保 git 在 PATH 中（或设置 GIT_EXE）。');
  }
  const result = spawnSync(git, args, {
    cwd: options.cwd ?? REPO_ROOT,
    encoding: 'utf8',
    windowsHide: true,
    maxBuffer: 64 * 1024 * 1024
  });
  const status = result.status ?? 1;
  if (status !== 0 && !options.allowFailure) {
    const detail = (result.stderr || result.stdout || '').trim();
    throw new Error(`git ${args.join(' ')} 失败（exit ${status}）${detail ? ': ' + detail : ''}`);
  }
  return result;
}

function sha256(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex');
}

function normalizeLf(text) {
  return text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
}

function lfPatchText(path) {
  let text = normalizeLf(readFileSync(path, 'utf8'));
  if (!text.endsWith('\n')) {
    text += '\n';
  }
  return text;
}

function isGitCheckout(path) {
  if (!existsSync(join(path, '.git'))) {
    return false;
  }
  const probe = runGit(['-C', path, 'rev-parse', '--is-inside-work-tree'], {
    allowFailure: true,
    cwd: REPO_ROOT
  });
  return probe.status === 0 && (probe.stdout || '').trim() === 'true';
}

function checkPreconditions() {
  if (!findGit()) {
    throw new Error('未找到 git，请安装 Git 并确保 git 在 PATH 中（或设置 GIT_EXE）。');
  }
  if (!existsSync(PATCH_FILE)) {
    throw new Error(`缺少补丁文件: ${PATCH_FILE}`);
  }
  for (const relative of NEW_FILES) {
    const source = join(FILES_DIR, relative);
    if (!existsSync(source)) {
      throw new Error(`缺少补丁新增文件: ${source}`);
    }
  }
}

function copyDirectory(source, destination) {
  mkdirSync(destination, { recursive: true });
  for (const entry of readdirSync(source, { withFileTypes: true })) {
    const sourcePath = join(source, entry.name);
    const targetPath = join(destination, entry.name);
    if (entry.isDirectory()) {
      copyDirectory(sourcePath, targetPath);
    } else if (entry.isFile()) {
      copyFileSync(sourcePath, targetPath);
    }
  }
}

function readHead() {
  const result = runGit(['-C', MOBILEGLUES_DIR, 'rev-parse', 'HEAD'], { allowFailure: true });
  if (result.status !== 0) {
    return '';
  }
  return (result.stdout || '').trim().toLowerCase();
}

function localDiffForPatchedFiles() {
  return runGit([
    '-c', 'core.autocrlf=false',
    '-C', MOBILEGLUES_DIR,
    'diff', '--no-color', '--no-ext-diff', '--full-index',
    '--src-prefix=a/', '--dst-prefix=b/',
    UPSTREAM_COMMIT, '--', ...PATCHED_FILES
  ]);
}

function verifyCurrentCheckout() {
  let ok = true;
  log(`repository: ${REPO_ROOT}`);
  log(`upstream:   ${UPSTREAM_URL} @ ${UPSTREAM_SHORT}`);
  if (!existsSync(MOBILEGLUES_DIR) || !isGitCheckout(MOBILEGLUES_DIR)) {
    fail(`未找到 MobileGlues Git 检出目录: ${MOBILEGLUES_DIR}`);
    return 1;
  }

  const head = readHead();
  if (head === UPSTREAM_COMMIT) {
    log(`HEAD:       ${head} [PASS ${UPSTREAM_SHORT}]`);
  } else {
    ok = false;
    log(`HEAD:       ${head || '<unavailable>'} [FAIL expected ${UPSTREAM_COMMIT}]`);
  }

  for (const relative of NEW_FILES) {
    const localPath = join(MOBILEGLUES_DIR, relative);
    const patchPath = join(FILES_DIR, relative);
    if (!existsSync(localPath)) {
      ok = false;
      log(`new file:   ${relative} [FAIL missing in checkout]`);
      continue;
    }
    const localHash = sha256(localPath);
    const patchHash = sha256(patchPath);
    if (localHash === patchHash) {
      log(`new file:   ${relative} sha256 ${localHash} [PASS matches patches/mobileglues/files]`);
    } else {
      ok = false;
      log(`new file:   ${relative} [FAIL sha256 mismatch: local=${localHash} patch=${patchHash}]`);
    }
  }

  const expectedPatch = lfPatchText(PATCH_FILE);
  const actualDiff = normalizeLf((localDiffForPatchedFiles().stdout || ''));
  if (actualDiff === expectedPatch) {
    log(`git diff:   ${PATCHED_FILES.join(', ')} [PASS matches patch exactly, ${Buffer.byteLength(expectedPatch, 'utf8')} bytes]`);
  } else {
    ok = false;
    log('git diff:   [FAIL local diff does not match hhmcl_ohos_framegen_and_egl.patch]');
    log(`  patch bytes=${Buffer.byteLength(expectedPatch, 'utf8')}  local diff bytes=${Buffer.byteLength(actualDiff, 'utf8')}`);
  }

  const trackedDirty = runGit(['-C', MOBILEGLUES_DIR, 'diff', '--name-only', UPSTREAM_COMMIT, '--'], {
    allowFailure: true
  });
  const changedPaths = (trackedDirty.stdout || '').split(/\r?\n/).map(s => s.trim()).filter(Boolean);
  const unexpected = changedPaths.filter(path => !PATCHED_FILES.includes(path));
  if (unexpected.length > 0) {
    ok = false;
    log(`unexpected tracked modifications: ${unexpected.join(', ')} [FAIL]`);
  }

  if (ok) {
    log('CHECK PASSED — local third_party/MobileGlues matches the pinned upstream + patch set.');
    return 0;
  }
  log('CHECK FAILED — run "node tools/sync_mobileglues.mjs" to restore a clean patched checkout.');
  return 1;
}

function ensureCleanCheckoutAtPinnedCommit() {
  if (!existsSync(MOBILEGLUES_DIR)) {
    log(`cloning ${UPSTREAM_URL} -> ${MOBILEGLUES_DIR}`);
    mkdirSync(dirname(MOBILEGLUES_DIR), { recursive: true });
    runGit(['clone', UPSTREAM_URL, MOBILEGLUES_DIR]);
    log('checking out pinned commit');
    runGit(['-C', MOBILEGLUES_DIR, 'checkout', UPSTREAM_COMMIT]);
  } else {
    if (!isGitCheckout(MOBILEGLUES_DIR)) {
      throw new Error(`目标目录存在但不是 Git 检出: ${MOBILEGLUES_DIR}`);
    }
    const head = readHead();
    if (head === UPSTREAM_COMMIT) {
      log(`existing checkout already at ${UPSTREAM_SHORT}`);
    } else {
      const status = runGit(['-C', MOBILEGLUES_DIR, 'status', '--porcelain'], {
        allowFailure: true
      });
      if (status.status !== 0 || (status.stdout || '').trim().length > 0) {
        throw new Error('现有 MobileGlues 目录不在锁定 commit 且工作树不干净；为避免覆盖本地改动，已停止。');
      }
      log(`checking out pinned commit (was ${head || 'unknown'})`);
      let checkout = runGit(['-C', MOBILEGLUES_DIR, 'checkout', UPSTREAM_COMMIT], {
        allowFailure: true
      });
      if (checkout.status !== 0) {
        log('pinned commit not present locally; fetching origin');
        runGit(['-C', MOBILEGLUES_DIR, 'fetch', 'origin']);
        runGit(['-C', MOBILEGLUES_DIR, 'checkout', UPSTREAM_COMMIT]);
      }
    }
  }
  log('initializing recursive submodules');
  runGit(['-C', MOBILEGLUES_DIR, 'submodule', 'update', '--init', '--recursive']);
}

function applyPatchSet() {
  log('copying HHMCL-authored files into checkout');
  copyDirectory(FILES_DIR, MOBILEGLUES_DIR);

  if (!existsSync(PATCH_FILE)) {
    throw new Error(`缺少补丁文件: ${PATCH_FILE}`);
  }
  const check = runGit(['-C', MOBILEGLUES_DIR, 'apply', '--check', PATCH_FILE], {
    allowFailure: true
  });
  if (check.status === 0) {
    log('applying hhmcl_ohos_framegen_and_egl.patch');
    runGit(['-C', MOBILEGLUES_DIR, 'apply', PATCH_FILE]);
    return;
  }
  const reverse = runGit(['-C', MOBILEGLUES_DIR, 'apply', '--reverse', '--check', PATCH_FILE], {
    allowFailure: true
  });
  if (reverse.status === 0) {
    log('patch already applied; skipping');
    return;
  }
  const detail = (check.stderr || check.stdout || '').trim();
  throw new Error(`补丁无法应用，且未检测到已应用版本：${detail || 'git apply --check failed'}`);
}

function printHelp() {
  console.log(`Usage: node tools/sync_mobileglues.mjs [--check]

  (no arguments)  Clone MobileGlues when needed, checkout ${UPSTREAM_SHORT},
                  initialize recursive submodules, copy patches/mobileglues/files,
                  and apply patches/mobileglues/hhmcl_ohos_framegen_and_egl.patch.
                  Re-running is idempotent and skips an already-applied patch.
  --check         Read-only verification: HEAD == ${UPSTREAM_COMMIT},
                  new-file hashes, and git diff of the patched files match the patch.
  --help          Show this help.
`);
}

function main() {
  const args = process.argv.slice(2);
  const checkOnly = args.includes('--check');
  const helpOnly = args.includes('--help') || args.includes('-h');
  if (helpOnly) {
    printHelp();
    return;
  }
  const unknown = args.filter(arg => arg !== '--check' && arg !== '--help' && arg !== '-h');
  if (unknown.length > 0) {
    throw new Error(`未知参数: ${unknown.join(' ')}（使用 --help 查看用法）`);
  }

  checkPreconditions();
  if (checkOnly) {
    const code = verifyCurrentCheckout();
    if (code !== 0) {
      process.exitCode = code;
    }
    return;
  }

  ensureCleanCheckoutAtPinnedCommit();
  applyPatchSet();
  log('sync complete');
  log('verifying resulting checkout');
  const code = verifyCurrentCheckout();
  if (code !== 0) {
    process.exitCode = code;
  }
}

try {
  main();
} catch (error) {
  fail(error instanceof Error ? error.message : String(error));
}
