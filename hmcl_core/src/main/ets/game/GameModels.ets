import { CoreResult } from '../common/CoreTypes';
import { AccountProfile } from '../auth/AuthModels';
import { ModLoaderType } from '../mod/ModModels';
import { RendererBackend } from '../runtime/RuntimeModels';

export enum VersionIsolationMode {
  ISOLATED = 'isolated', // Each version uses .minecraft/versions/<id> as gameDir
  SHARED = 'shared'      // All versions share .minecraft as gameDir
}

export interface VersionSettings {
  versionId: string;
  isolationMode: VersionIsolationMode;
  maxMemoryMb: number;
  minMemoryMb: number;
  javaRuntimeId: string;      // 'auto' or registered runtime ID
  renderer: RendererBackend;
  extraJvmArgs: string[];
  extraGameArgs: string[];
      resolutionScale?: number;   // 0.35 ~ 1.0; undefined = inherit global default resolution scale
  fullscreen: boolean;
  notes?: string;
}

export interface GameInstance {
  id: string;
  minecraftVersion: string;
  inheritsFrom?: string;
  modLoader: ModLoaderType;
  modLoaderVersion?: string;
  versionDir: string;
  gameDir: string;            // Resolved by isolationMode
  jarPath: string;
  jsonPath: string;
  modCount: number;
  lastPlayedAt?: number;
  settings: VersionSettings;
}

export interface ArtifactDownloadInfo {
  path?: string;
  sha1?: string;
  size?: number;
  url?: string;
}

export interface LibraryRuleOs {
  name?: string;
  arch?: string;
  version?: string;
}

export interface LibraryRule {
  action: 'allow' | 'disallow';
  os?: LibraryRuleOs;
}

export interface LibraryDownloadsInfo {
  artifact?: ArtifactDownloadInfo;
}

export interface LibraryEntry {
  name: string;
  url?: string;
  downloads?: LibraryDownloadsInfo;
  rules?: LibraryRule[];
  natives?: Record<string, string>;
}

export interface VersionArgumentsInfo {
  game?: Array<string | Record<string, Object>>;
  jvm?: Array<string | Record<string, Object>>;
}

export interface VersionAssetIndexInfo {
  id: string;
  sha1?: string;
  size?: number;
  totalSize?: number;
  url: string;
}

export interface VersionDownloadsInfo {
  client?: ArtifactDownloadInfo;
}

export interface VersionJavaInfo {
  component?: string;
  majorVersion: number;
}

export interface MinecraftVersionJson {
  id: string;
  inheritsFrom?: string;
  type?: string;
  mainClass: string;
  minecraftArguments?: string;
  arguments?: VersionArgumentsInfo;
  assetIndex?: VersionAssetIndexInfo;
  assets?: string;
  downloads?: VersionDownloadsInfo;
  javaVersion?: VersionJavaInfo;
  libraries: LibraryEntry[];
}

export interface LaunchAccountSummaryInfo {
  username: string;
  uuid: string;
  accountType: string;
}

/**
 * Canonical launch specification produced by Phase 1 LaunchOptionsBuilder
 * and consumed directly by Phase 2 native_runtime OpenJDK launcher.
 */
export interface LaunchSpec {
  schemaVersion: number;      // Currently 1
  versionId: string;
  minecraftVersion: string;
  gameDir: string;
  assetsDir: string;
  assetIndex: string;
  nativesDir: string;
  javaHome: string;
      requiredJavaMajor: number;
      renderer: RendererBackend;
      resolutionScale: number;
      mainClass: string;
  classpath: string[];
  jvmArgs: string[];
  gameArgs: string[];
  env: Record<string, string>;
  accountSummary: LaunchAccountSummaryInfo;
  warnings: string[];
}

export interface IGameRepository {
  getBaseDir(): string;
  ensureDirectoryLayout(): Promise<void>;
  listInstances(): Promise<GameInstance[]>;
  getInstance(versionId: string): Promise<GameInstance | undefined>;
  loadMergedVersionJson(versionId: string): Promise<CoreResult<MinecraftVersionJson>>;
  saveVersionSettings(settings: VersionSettings): Promise<void>;
  deleteInstance(versionId: string): Promise<CoreResult<boolean>>;
}

export interface ILaunchOptionsBuilder {
  buildLaunchSpec(
    instance: GameInstance,
    account: AccountProfile,
    javaHome: string
  ): Promise<CoreResult<LaunchSpec>>;
}
