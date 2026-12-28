// Common contracts
export {
  LogLevel,
  LogEntry,
  CoreError,
  CoreResult,
  ResultFactory,
  CancellationToken,
  SimpleCancellationToken,
  ProgressSnapshot,
  ProgressListener,
  LogListener
} from './src/main/ets/common/CoreTypes';

// Auth contracts
export {
  AccountType,
  AccountProfile,
  DeviceCodeChallenge,
  AuthlibServerMeta,
  IAuthRepository,
  IOfflineAuthService,
  IMicrosoftAuthService,
  IAuthlibInjectorService
} from './src/main/ets/auth/AuthModels';

// Download contracts
export {
  DownloadSourceType,
  MinecraftReleaseType,
  VersionSummary,
  VersionManifest,
  DownloadTaskItem,
  DownloadOptions,
  DownloadBatchReport,
  IDownloadProvider,
  IDownloadScheduler
} from './src/main/ets/download/DownloadModels';

// Game & Launch contracts
export {
  VersionIsolationMode,
  VersionSettings,
  GameInstance,
  ArtifactDownloadInfo,
  LibraryDownloadsInfo,
  LibraryRuleOs,
  LibraryRule,
  LibraryEntry,
  VersionArgumentsInfo,
  VersionAssetIndexInfo,
  VersionDownloadsInfo,
  VersionJavaInfo,
  MinecraftVersionJson,
  LaunchAccountSummaryInfo,
  LaunchSpec,
  IGameRepository,
  ILaunchOptionsBuilder
} from './src/main/ets/game/GameModels';

// Mod contracts
export {
  ModLoaderType,
  LocalModInfo,
  ModSearchQuery,
  RemoteModSummary,
  RemoteModFile,
  RemoteModVersion,
  ModpackManifest,
  ILocalModManager,
  IRemoteModRepository
} from './src/main/ets/mod/ModModels';

// Runtime contracts
export {
  RendererBackend,
  JavaRuntimeInfo,
  JavaRuntimeDownloadOption,
  RuntimeEnvironmentReport,
  LaunchExecutionReport,
  IRuntimeManager
} from './src/main/ets/runtime/RuntimeModels';

// Common infrastructure (WP-2)
export {
  HmclLogger,
  hmclLogger
} from './src/main/ets/common/HmclLogger';
export { PathUtils } from './src/main/ets/common/PathUtils';
export { FileSystemHelper } from './src/main/ets/common/FileSystemHelper';
export {
  HashUtils,
  PureHashUtils
} from './src/main/ets/common/HashUtils';
export { ConfigStore } from './src/main/ets/common/ConfigStore';

// Download providers and concurrent scheduler (WP-2)
export {
  OfficialDownloadProvider,
  BmclapiDownloadProvider,
  DownloadProviderFactory
} from './src/main/ets/download/DownloadProvider';
export { DownloadScheduler } from './src/main/ets/download/DownloadScheduler';

// Auth services and repository (WP-3)
export { OfflineAuthService } from './src/main/ets/auth/OfflineAuthService';
export {
  MicrosoftAuthService,
  MicrosoftAuthConfig,
  DEFAULT_MICROSOFT_CLIENT_ID
} from './src/main/ets/auth/MicrosoftAuthService';
export { AuthlibInjectorService } from './src/main/ets/auth/AuthlibInjectorService';
export { SkinService } from './src/main/ets/auth/SkinService';
export {
  AuthRepository,
  ACCOUNTS_STORAGE_KEY
} from './src/main/ets/auth/AuthRepository';

// Game download / version management / launch builder (WP-4)
export { VersionListService } from './src/main/ets/download/VersionListService';
export {
  GameInstallTask,
  GameInstallReport,
  AssetIndexDocument,
  AssetIndexObjectEntry
} from './src/main/ets/download/GameInstallTask';
export { GameRepository } from './src/main/ets/game/GameRepository';
export { LaunchOptionsBuilder } from './src/main/ets/game/LaunchOptionsBuilder';

// Mod management, metadata parsing and remote repositories (WP-4)
export {
  ZipMetadataReader,
  ZipEntryInfo,
  ZipModMetadata
} from './src/main/ets/mod/ZipMetadataReader';
export { LocalModManager } from './src/main/ets/mod/LocalModManager';
export {
  ModrinthRepository,
  MODRINTH_API_BASE,
  MODRINTH_USER_AGENT
} from './src/main/ets/mod/ModrinthRepository';
export {
  FabricInstaller,
  FabricLoaderInfo,
  FabricInstallReport
} from './src/main/ets/mod/FabricInstaller';
export {
  ModpackManager,
  ModpackInspectInfo,
  ModpackExportOptions,
  ModpackImportReport
} from './src/main/ets/mod/ModpackManager';
export {
  ForgeInstaller,
  ForgeLoaderInfo,
  ForgeInstallReport
} from './src/main/ets/mod/ForgeInstaller';
export {
  NeoForgeInstaller,
  NeoForgeInstallReport
} from './src/main/ets/mod/NeoForgeInstaller';

// Runtime management (WP-4)
export {
  RuntimeManager,
  JAVA_RUNTIMES_STORAGE_KEY
} from './src/main/ets/runtime/RuntimeManager';
export { JavaRuntimeInstaller } from './src/main/ets/runtime/JavaRuntimeInstaller';
