import { CoreResult } from '../common/CoreTypes';
import { LaunchSpec } from '../game/GameModels';

export enum RendererBackend {
  MOBILE_GLUES = 'mobile_glues',
  GL4ES = 'gl4es',
  ZINK_VULKAN = 'zink_vulkan'
}

export interface JavaRuntimeInfo {
  id: string;
  name: string;
  majorVersion: number;       // 8, 17, 21, 25, etc.
  arch: string;               // arm64-v8a
  homeDir: string;            // Root directory containing bin/ & lib/
  verified: boolean;
  sourceNote?: string;
}

export interface JavaRuntimeDownloadOption {
  id: string;
  majorVersion: number;
  displayName: string;
  javaVersion: string;
  fileName: string;
  sizeBytes: number;
  sha256: string;
  primaryUrl: string;
  fallbackUrls: string[];
  recommendedFor: string;
}

export interface RuntimeEnvironmentReport {
  abi: string;
  libcType: string;
  jitAllowed: boolean;
  totalMemoryMb: number;
  pageSizeBytes: number;
  phase: string;
  diagnostics: string;
  installedRuntimes: JavaRuntimeInfo[];
}

export interface LaunchExecutionReport {
  launched: boolean;
  dryRunOnly: boolean;
  code: string;
  message: string;
  specValidationSummary: string;
}

export interface IRuntimeManager {
  probeDeviceEnvironment(): Promise<RuntimeEnvironmentReport>;
  listInstalledJavaRuntimes(): Promise<JavaRuntimeInfo[]>;
  registerJavaRuntimeDir(homeDir: string, displayName?: string): Promise<CoreResult<JavaRuntimeInfo>>;
  removeJavaRuntime(runtimeId: string): Promise<CoreResult<boolean>>;
  selectBestJavaRuntime(requiredMajor: number): Promise<JavaRuntimeInfo | undefined>;
  validateAndDryRunLaunch(spec: LaunchSpec): Promise<CoreResult<LaunchExecutionReport>>;
}
