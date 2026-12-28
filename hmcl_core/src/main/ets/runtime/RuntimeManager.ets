import {
  NativeEnvironmentProbe,
  NativeLaunchStubResult,
  NativeRuntimeClient,
  NativeValidationResult
} from 'native_runtime';
import { BusinessError } from '@kit.BasicServicesKit';
import { ConfigStore } from '../common/ConfigStore';
import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { PureHashUtils } from '../common/HashUtils';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import { LaunchSpec } from '../game/GameModels';
import {
  IRuntimeManager,
  JavaRuntimeInfo,
  LaunchExecutionReport,
  RuntimeEnvironmentReport
} from './RuntimeModels';

export const JAVA_RUNTIMES_STORAGE_KEY: string = 'java_runtimes_v1';

const DEFAULT_PAGE_SIZE_BYTES: number = 4096;
const FALLBACK_ABI: string = 'unknown';
const FALLBACK_ARCH: string = 'arm64-v8a';

interface RawReleaseInfo {
  majorVersion: number;
  osArch: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Manages OHOS OpenJDK runtimes and bridges native runtime diagnostics.
 *
 * Registered JDK directories are validated (release, bin/java,
 * lib/server/libjvm.so) and persisted through ConfigStore. When no ConfigStore
 * is provided an in-memory list is used (useful for tests/preview).
 */
export class RuntimeManager implements IRuntimeManager {
  private readonly store: ConfigStore | undefined;
  private readonly storageKey: string;
  private memoryRuntimes: JavaRuntimeInfo[] = [];
  private operationTail: Promise<void> = Promise.resolve();

  public constructor(
    storeOrFilesDir?: ConfigStore | string,
    storageKey: string = JAVA_RUNTIMES_STORAGE_KEY
  ) {
    if (storeOrFilesDir === undefined) {
      this.store = undefined;
    } else if (typeof storeOrFilesDir === 'string') {
      this.store = new ConfigStore(storeOrFilesDir);
    } else {
      this.store = storeOrFilesDir;
    }
    this.storageKey = storageKey.length > 0 ? storageKey : JAVA_RUNTIMES_STORAGE_KEY;
  }

  public static create(filesDir: string): RuntimeManager {
    return new RuntimeManager(filesDir);
  }

  /**
   * Probe the native runtime through NAPI; gracefully degrade to a simulated
   * diagnostic report when the native library is unavailable (preview/non-device).
   */
  public async probeDeviceEnvironment(): Promise<RuntimeEnvironmentReport> {
    let runtimes: JavaRuntimeInfo[] = [];
    try {
      runtimes = await this.listInstalledJavaRuntimes();
    } catch (error) {
      runtimes = [];
    }
    try {
      const probe: NativeEnvironmentProbe = NativeRuntimeClient.probeEnvironment();
      if (probe === undefined || probe === null) {
        throw new Error('Native Runtime 探针返回为空');
      }
      const report: RuntimeEnvironmentReport = {
        abi: probe.abi !== undefined && probe.abi.length > 0 ? probe.abi : FALLBACK_ABI,
        libcType: probe.libcType !== undefined && probe.libcType.length > 0
          ? probe.libcType
          : FALLBACK_ABI,
        jitAllowed: probe.jitAllowed === true,
        totalMemoryMb: typeof probe.totalMemoryMb === 'number' && probe.totalMemoryMb >= 0
          ? probe.totalMemoryMb
          : 0,
        pageSizeBytes: typeof probe.pageSizeBytes === 'number' && probe.pageSizeBytes > 0
          ? probe.pageSizeBytes
          : DEFAULT_PAGE_SIZE_BYTES,
        phase: probe.phase !== undefined && probe.phase.length > 0
          ? probe.phase
          : 'phase1-shell',
        diagnostics: probe.diagnostics !== undefined ? probe.diagnostics : '',
        installedRuntimes: runtimes
      };
      return report;
    } catch (error) {
      const message: string = RuntimeManager.describeError(error as Object);
      HmclLogger.getInstance().warn(
        'RuntimeManager',
        `Native Runtime 探针不可用，已降级为模拟诊断: ${message}`
      );
      const fallback: RuntimeEnvironmentReport = {
        abi: FALLBACK_ABI,
        libcType: FALLBACK_ABI,
        jitAllowed: false,
        totalMemoryMb: 0,
        pageSizeBytes: DEFAULT_PAGE_SIZE_BYTES,
        phase: 'phase1-fallback-simulation',
        diagnostics: `Native Runtime 探针不可用（可能为非真机或预览环境）: ${message}`,
        installedRuntimes: runtimes
      };
      return fallback;
    }
  }

  public listInstalledJavaRuntimes(): Promise<JavaRuntimeInfo[]> {
    return this.runExclusive(async (): Promise<JavaRuntimeInfo[]> => {
      const loaded: CoreResult<JavaRuntimeInfo[]> = await this.loadRuntimes();
      if (!loaded.ok || loaded.data === undefined) {
        HmclLogger.getInstance().error(
          'RuntimeManager',
          `读取 Java 运行时列表失败: ${RuntimeManager.errorText(loaded)}`
        );
        return [];
      }
      return RuntimeManager.cloneList(loaded.data);
    });
  }

  public registerJavaRuntimeDir(
    homeDir: string,
    displayName?: string
  ): Promise<CoreResult<JavaRuntimeInfo>> {
    return this.runExclusive(async (): Promise<CoreResult<JavaRuntimeInfo>> => {
      const inspectResult: CoreResult<JavaRuntimeInfo> =
        await this.inspectRuntimeDirectory(homeDir, displayName);
      if (!inspectResult.ok || inspectResult.data === undefined) {
        return inspectResult;
      }
      const info: JavaRuntimeInfo = inspectResult.data;
      const loaded: CoreResult<JavaRuntimeInfo[]> = await this.loadRuntimes();
      if (!loaded.ok || loaded.data === undefined) {
        return RuntimeManager.copyFailure<JavaRuntimeInfo>(
          loaded,
          'RUNTIME_STORAGE_READ_FAILED',
          '读取 Java 运行时存储失败'
        );
      }
      const updated: JavaRuntimeInfo[] = [];
      for (const existing of loaded.data) {
        if (existing.id === info.id ||
          PathUtils.normalize(existing.homeDir) === PathUtils.normalize(info.homeDir)) {
          continue;
        }
        updated.push(existing);
      }
      updated.push(info);
      const saved: CoreResult<boolean> = await this.saveRuntimes(updated);
      if (!saved.ok) {
        return RuntimeManager.copyFailure<JavaRuntimeInfo>(
          saved,
          'RUNTIME_PERSIST_FAILED',
          '保存 Java 运行时失败'
        );
      }
      HmclLogger.getInstance().info(
        'RuntimeManager',
        `已注册 Java 运行时: ${info.name} (${info.homeDir})`
      );
      return ResultFactory.success<JavaRuntimeInfo>(RuntimeManager.cloneRuntime(info));
    });
  }

  public removeJavaRuntime(runtimeId: string): Promise<CoreResult<boolean>> {
    return this.runExclusive(async (): Promise<CoreResult<boolean>> => {
      const trimmedId: string = runtimeId.trim();
      if (trimmedId.length === 0) {
        return ResultFactory.failure<boolean>('RUNTIME_INVALID_ID', '运行时 ID 不能为空');
      }
      const loaded: CoreResult<JavaRuntimeInfo[]> = await this.loadRuntimes();
      if (!loaded.ok || loaded.data === undefined) {
        return RuntimeManager.copyFailure<boolean>(
          loaded,
          'RUNTIME_STORAGE_READ_FAILED',
          '读取 Java 运行时存储失败'
        );
      }
      const remaining: JavaRuntimeInfo[] = [];
      let removed: boolean = false;
      for (const existing of loaded.data) {
        if (existing.id === trimmedId) {
          removed = true;
        } else {
          remaining.push(existing);
        }
      }
      if (!removed) {
        return ResultFactory.success<boolean>(false);
      }
      const saved: CoreResult<boolean> = await this.saveRuntimes(remaining);
      if (!saved.ok) {
        return RuntimeManager.copyFailure<boolean>(
          saved,
          'RUNTIME_PERSIST_FAILED',
          '保存 Java 运行时失败'
        );
      }
      return ResultFactory.success<boolean>(true);
    });
  }

  /**
   * Prefer an exact major version match; otherwise select the smallest
   * installed major version greater than requiredMajor (upward compatible).
   */
  public selectBestJavaRuntime(requiredMajor: number): Promise<JavaRuntimeInfo | undefined> {
    return this.runExclusive(async (): Promise<JavaRuntimeInfo | undefined> => {
      const loaded: CoreResult<JavaRuntimeInfo[]> = await this.loadRuntimes();
      if (!loaded.ok || loaded.data === undefined) {
        HmclLogger.getInstance().warn(
          'RuntimeManager',
          `选择 Java 运行时失败: ${RuntimeManager.errorText(loaded)}`
        );
        return undefined;
      }
      let exact: JavaRuntimeInfo | undefined = undefined;
      let higher: JavaRuntimeInfo | undefined = undefined;
      for (const runtime of loaded.data) {
        if (runtime.verified !== true) {
          continue;
        }
        if (runtime.majorVersion === requiredMajor) {
          if (exact === undefined) {
            exact = runtime;
          }
        } else if (runtime.majorVersion > requiredMajor) {
          if (higher === undefined || runtime.majorVersion < higher.majorVersion) {
            higher = runtime;
          }
        }
      }
      if (exact !== undefined) {
        return RuntimeManager.cloneRuntime(exact);
      }
      if (higher !== undefined) {
        return RuntimeManager.cloneRuntime(higher);
      }
      return undefined;
    });
  }

  /**
   * Validate a LaunchSpec through NAPI and invoke the Phase 1 launch stub.
   * Returns a LaunchExecutionReport describing the dry-run result.
   */
  public async validateAndDryRunLaunch(spec: LaunchSpec): Promise<CoreResult<LaunchExecutionReport>> {
    let specJson: string = '';
    try {
      specJson = JSON.stringify(spec);
    } catch (error) {
      return ResultFactory.failure<LaunchExecutionReport>(
        'LAUNCH_SPEC_SERIALIZE_FAILED',
        'LaunchSpec 序列化失败',
        RuntimeManager.describeError(error as Object)
      );
    }
    let validation: NativeValidationResult;
    try {
      validation = NativeRuntimeClient.validateLaunchSpec(specJson);
    } catch (error) {
      const message: string = RuntimeManager.describeError(error as Object);
      HmclLogger.getInstance().error('RuntimeManager', `Native Runtime 校验不可用: ${message}`);
      return ResultFactory.failure<LaunchExecutionReport>(
        'RUNTIME_NATIVE_UNAVAILABLE',
        `Native Runtime 校验不可用: ${message}`,
        message
      );
    }
    if (validation === undefined || validation === null) {
      return ResultFactory.failure<LaunchExecutionReport>(
        'RUNTIME_NATIVE_UNAVAILABLE',
        'Native Runtime 校验返回为空'
      );
    }
    const summary: string = validation.summary !== undefined ? validation.summary : '';
    if (validation.valid !== true) {
      const errorCode: string = validation.errorCode !== undefined &&
        validation.errorCode.length > 0
        ? validation.errorCode
        : 'LAUNCH_SPEC_INVALID';
      const errorMessage: string = summary.length > 0
        ? summary
        : 'LaunchSpec 校验失败，无法启动游戏';
      return ResultFactory.failure<LaunchExecutionReport>(
        errorCode,
        errorMessage,
        summary
      );
    }
    let stub: NativeLaunchStubResult;
    try {
      stub = NativeRuntimeClient.launchGameStub(specJson);
    } catch (error) {
      const message: string = RuntimeManager.describeError(error as Object);
      HmclLogger.getInstance().error('RuntimeManager', `Native Runtime 启动桩调用失败: ${message}`);
      return ResultFactory.failure<LaunchExecutionReport>(
        'RUNTIME_NATIVE_ERROR',
        `Native Runtime 启动桩调用失败: ${message}`,
        message
      );
    }
    if (stub === undefined || stub === null) {
      return ResultFactory.failure<LaunchExecutionReport>(
        'RUNTIME_NATIVE_ERROR',
        'Native Runtime 启动桩返回为空'
      );
    }
    const launched: boolean = stub.launched === true;
    const report: LaunchExecutionReport = {
      launched: launched,
      dryRunOnly: !launched,
      code: stub.code !== undefined ? stub.code : '',
      message: stub.message !== undefined ? stub.message : '',
      specValidationSummary: summary
    };
    return ResultFactory.success<LaunchExecutionReport>(report);
  }

  // ---------------------------------------------------------------------------
  // JDK inspection helpers
  // ---------------------------------------------------------------------------

  private async inspectRuntimeDirectory(
    homeDir: string,
    displayName?: string
  ): Promise<CoreResult<JavaRuntimeInfo>> {
    const trimmedHome: string = homeDir.trim();
    if (trimmedHome.length === 0) {
      return ResultFactory.failure<JavaRuntimeInfo>(
        'RUNTIME_INVALID_PATH',
        'JDK 目录不能为空'
      );
    }
    const normalizedHome: string = PathUtils.normalize(trimmedHome);
    const releasePath: string = PathUtils.join(normalizedHome, 'release');
    const hasRelease: boolean = FileSystemHelper.isFileSync(releasePath);
    const hasJavaBin: boolean =
      FileSystemHelper.isFileSync(PathUtils.join(normalizedHome, 'bin', 'java')) ||
      FileSystemHelper.isFileSync(PathUtils.join(normalizedHome, 'jre', 'bin', 'java'));
    const hasLibJvm: boolean =
      FileSystemHelper.isFileSync(PathUtils.join(normalizedHome, 'lib', 'server', 'libjvm.so')) ||
      FileSystemHelper.isFileSync(PathUtils.join(normalizedHome, 'jre', 'lib', 'aarch64', 'server', 'libjvm.so')) ||
      FileSystemHelper.isFileSync(PathUtils.join(normalizedHome, 'lib', 'aarch64', 'server', 'libjvm.so')) ||
      FileSystemHelper.isFileSync(PathUtils.join(normalizedHome, 'jre', 'lib', 'server', 'libjvm.so'));

    if (!hasLibJvm) {
      return ResultFactory.failure<JavaRuntimeInfo>(
        'RUNTIME_INVALID_JDK',
        `无效的 OHOS OpenJDK 目录（${normalizedHome}），未找到 libjvm.so（支持 JDK 8/17/21/25 标准目录结构）`
      );
    }
    if (!hasJavaBin && !hasRelease) {
      return ResultFactory.failure<JavaRuntimeInfo>(
        'RUNTIME_INVALID_JDK',
        `无效的 OHOS OpenJDK 目录（${normalizedHome}），缺少 bin/java 与 release 文件`
      );
    }

    let majorVersion: number = 0;
    let osArch: string = 'arm64-v8a';
    if (hasRelease) {
      const releaseResult: CoreResult<string> = await FileSystemHelper.readText(releasePath);
      if (releaseResult.ok && releaseResult.data !== undefined) {
        const releaseInfo: RawReleaseInfo = RuntimeManager.parseReleaseFile(releaseResult.data);
        majorVersion = releaseInfo.majorVersion;
        osArch = releaseInfo.osArch;
      }
    }
    if (!(majorVersion > 0)) {
      const hintText: string = `${displayName !== undefined ? displayName : ''} ${PathUtils.basename(normalizedHome)}`;
      const matched: RegExpMatchArray | null = hintText.match(/(?:jdk|java|jre)[\s_-]*(\d{1,2})/i);
      if (matched !== null && matched.length >= 2) {
        const parsedHint: number = parseInt(matched[1], 10);
        if (!isNaN(parsedHint) && parsedHint > 0) {
          majorVersion = parsedHint;
        }
      }
    }
    if (!(majorVersion > 0)) {
      return ResultFactory.failure<JavaRuntimeInfo>(
        'RUNTIME_VERSION_PARSE_FAILED',
        `无法从目录解析 OpenJDK 主版本号: ${normalizedHome}`
      );
    }
    const hashPart: string =
      PureHashUtils.sha1Text(normalizedHome).substring(0, 8);
    const id: string = 'jdk-' + majorVersion.toString() + '-' + hashPart;
    const baseName: string = PathUtils.basename(normalizedHome);
    let name: string = `OpenJDK Java ${majorVersion}`;
    if (displayName !== undefined && displayName.trim().length > 0) {
      name = displayName.trim();
    } else if (baseName.length > 0) {
      name = `OpenJDK Java ${majorVersion} (${baseName})`;
    }
    const info: JavaRuntimeInfo = {
      id: id,
      name: name,
      majorVersion: majorVersion,
      arch: osArch,
      homeDir: normalizedHome,
      verified: true,
      sourceNote: `OHOS OpenJDK 目录: ${normalizedHome}`
    };
    return ResultFactory.success<JavaRuntimeInfo>(info);
  }

  private static parseReleaseFile(text: string): RawReleaseInfo {
    const lines: string[] = text.split('\r\n').join('\n').split('\n');
    let javaVersion: string = '';
    let osArch: string = '';
    for (const line of lines) {
      const trimmed: string = line.trim();
      if (trimmed.startsWith('JAVA_VERSION=')) {
        javaVersion = RuntimeManager.stripReleaseQuotes(
          trimmed.substring('JAVA_VERSION='.length).trim()
        );
      } else if (trimmed.startsWith('OS_ARCH=')) {
        osArch = RuntimeManager.stripReleaseQuotes(
          trimmed.substring('OS_ARCH='.length).trim()
        );
      }
    }
    let majorVersion: number = RuntimeManager.parseJavaVersionMajor(javaVersion);
    if (!(majorVersion > 0)) {
      // Some minimal test releases may omit JAVA_VERSION; try a compact parse.
      majorVersion = 0;
    }
    let arch: string = FALLBACK_ARCH;
    const archLower: string = osArch.toLowerCase();
    if (archLower === 'aarch64' || archLower === 'arm64') {
      arch = 'arm64-v8a';
    } else if (archLower === 'arm' || archLower === 'armv7' || archLower === 'armv7l') {
      arch = 'armeabi-v7a';
    } else if (archLower === 'x86_64' || archLower === 'amd64') {
      arch = 'x86_64';
    } else if (archLower === 'x86' || archLower === 'i386' || archLower === 'i686') {
      arch = 'x86';
    } else if (osArch.length > 0) {
      arch = osArch;
    }
    const info: RawReleaseInfo = {
      majorVersion: majorVersion,
      osArch: arch
    };
    return info;
  }

  private static parseJavaVersionMajor(version: string): number {
    const trimmed: string = version.trim();
    if (trimmed.length === 0) {
      return 0;
    }
    let start: number = 0;
    if (trimmed.startsWith('1.')) {
      start = 2;
    }
    let digits: string = '';
    for (let i = start; i < trimmed.length; i++) {
      const ch: string = trimmed.charAt(i);
      if (ch >= '0' && ch <= '9') {
        digits += ch;
      } else {
        break;
      }
    }
    if (digits.length === 0) {
      return 0;
    }
    let value: number = 0;
    for (let i = 0; i < digits.length; i++) {
      value = value * 10 + (digits.charCodeAt(i) - 48);
    }
    return Math.floor(value);
  }

  private static stripReleaseQuotes(raw: string): string {
    let value: string = raw.trim();
    if (value.length >= 2) {
      const first: string = value.charAt(0);
      const last: string = value.charAt(value.length - 1);
      if ((first === '"' && last === '"') || (first === "'" && last === "'")) {
        value = value.substring(1, value.length - 1);
      }
    }
    return value;
  }

  // ---------------------------------------------------------------------------
  // Storage / utility helpers
  // ---------------------------------------------------------------------------

  private runExclusive<T>(task: () => Promise<T>): Promise<T> {
    const result: Promise<T> = this.operationTail.then((): Promise<T> => task());
    this.operationTail = result.then((): void => {
    }, (): void => {
    });
    return result;
  }

  private async loadRuntimes(): Promise<CoreResult<JavaRuntimeInfo[]>> {
    if (this.store === undefined) {
      return ResultFactory.success<JavaRuntimeInfo[]>(
        RuntimeManager.cloneList(this.memoryRuntimes)
      );
    }
    const readResult: CoreResult<JavaRuntimeInfo[]> =
      await this.store.getJson<JavaRuntimeInfo[]>(this.storageKey, []);
    if (!readResult.ok) {
      return ResultFactory.failure<JavaRuntimeInfo[]>(
        'RUNTIME_STORAGE_READ_FAILED',
        '读取 Java 运行时存储失败',
        RuntimeManager.errorText(readResult)
      );
    }
    if (readResult.data === undefined) {
      return ResultFactory.success<JavaRuntimeInfo[]>([]);
    }
    if (!Array.isArray(readResult.data)) {
      return ResultFactory.failure<JavaRuntimeInfo[]>(
        'RUNTIME_STORAGE_CORRUPT',
        'Java 运行时存储格式损坏：根节点应为数组'
      );
    }
    const result: JavaRuntimeInfo[] = [];
    for (const raw of readResult.data) {
      if (raw === undefined || raw === null) {
        continue;
      }
      if (typeof raw.id !== 'string' || raw.id.length === 0 ||
        typeof raw.homeDir !== 'string' || raw.homeDir.length === 0) {
        continue;
      }
      result.push(RuntimeManager.cloneRuntime(raw));
    }
    return ResultFactory.success<JavaRuntimeInfo[]>(result);
  }

  private async saveRuntimes(runtimes: JavaRuntimeInfo[]): Promise<CoreResult<boolean>> {
    if (this.store === undefined) {
      this.memoryRuntimes = RuntimeManager.cloneList(runtimes);
      return ResultFactory.success<boolean>(true);
    }
    const writeResult: CoreResult<boolean> =
      await this.store.setJson<JavaRuntimeInfo[]>(this.storageKey, runtimes);
    if (!writeResult.ok) {
      return ResultFactory.failure<boolean>(
        'RUNTIME_PERSIST_FAILED',
        '保存 Java 运行时失败',
        RuntimeManager.errorText(writeResult)
      );
    }
    return ResultFactory.success<boolean>(true);
  }

  private static cloneRuntime(runtime: JavaRuntimeInfo): JavaRuntimeInfo {
    const copy: JavaRuntimeInfo = {
      id: runtime.id,
      name: runtime.name,
      majorVersion: runtime.majorVersion,
      arch: runtime.arch,
      homeDir: runtime.homeDir,
      verified: runtime.verified === true
    };
    if (runtime.sourceNote !== undefined) {
      copy.sourceNote = runtime.sourceNote;
    }
    return copy;
  }

  private static cloneList(runtimes: JavaRuntimeInfo[]): JavaRuntimeInfo[] {
    const result: JavaRuntimeInfo[] = [];
    for (const runtime of runtimes) {
      result.push(RuntimeManager.cloneRuntime(runtime));
    }
    return result;
  }

  private static errorText<T>(result: CoreResult<T>): string {
    if (result.error === undefined) {
      return '未知错误';
    }
    if (result.error.detail !== undefined && result.error.detail.length > 0) {
      return `${result.error.message} (${result.error.detail})`;
    }
    return result.error.message;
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
    const be: BusinessError = error as BusinessError;
    if (typeof be.code === 'number' && typeof be.message === 'string' &&
      be.message.length > 0) {
      return `[${be.code}] ${be.message}`;
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
