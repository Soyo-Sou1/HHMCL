import { common, Want } from '@kit.AbilityKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AccountProfile,
  AccountType,
  AuthlibInjectorService,
  AuthlibServerMeta,
  AuthRepository,
  ConfigStore,
  CoreResult,
  DEFAULT_MICROSOFT_CLIENT_ID,
  DeviceCodeChallenge,
  DownloadOptions,
  DownloadProviderFactory,
  DownloadScheduler,
  DownloadSourceType,
  FabricInstallReport,
  FabricInstaller,
  FabricLoaderInfo,
  FileSystemHelper,
  ForgeInstallReport,
  ForgeInstaller,
  GameInstallReport,
  GameInstallTask,
  GameInstance,
  GameRepository,
  HmclLogger,
  IDownloadProvider,
  JavaRuntimeDownloadOption,
  JavaRuntimeInfo,
  JavaRuntimeInstaller,
  LaunchExecutionReport,
  LaunchOptionsBuilder,
  LaunchSpec,
  LocalModInfo,
  LocalModManager,
  LogEntry,
  LogLevel,
  MinecraftVersionJson,
  MicrosoftAuthConfig,
  MicrosoftAuthService,
  MinecraftReleaseType,
  ModpackExportOptions,
  ModpackImportReport,
  ModpackInspectInfo,
  ModpackManager,
  ModLoaderType,
  NeoForgeInstallReport,
  NeoForgeInstaller,
  ModSearchQuery,
  ModrinthRepository,
  OfflineAuthService,
  PathUtils,
  ProgressSnapshot,
  RemoteModSummary,
  RemoteModVersion,
  RendererBackend,
  ResultFactory,
  RuntimeEnvironmentReport,
  RuntimeManager,
  SimpleCancellationToken,
  SkinService,
  VersionIsolationMode,
  VersionListService,
  VersionManifest,
  VersionSettings,
  VersionSummary,
  hmclLogger
} from 'hmcl_core';
import { NativeGameState, NativeRuntimeClient } from 'native_runtime';
import {
  HmclThemePalette,
  HMCL_BLUE_THEME,
  HMCL_DARK_THEME,
  HMCL_EMERALD_THEME
} from '../theme/HmclTheme';
import { appChrome } from './AppChrome';
import { gamePerformanceService } from '../services/GamePerformanceService';

export const LAUNCHER_SETTINGS_STORAGE_KEY: string = 'launcher_settings_v1';

export enum LauncherTab {
  HOME = 'home',
  VERSIONS = 'versions',
  DOWNLOADS = 'downloads',
  MODS = 'mods',
  SETTINGS = 'settings',
  ACCOUNTS = 'accounts'
}

export interface LauncherSettings {
  downloadSource: DownloadSourceType;
  maxConcurrency: number;
  defaultMaxMemoryMb: number;
  defaultMinMemoryMb: number;
  defaultIsolationMode: VersionIsolationMode;
  defaultRenderer: RendererBackend;
  defaultResolutionScale: number;
  microsoftClientId: string;
  themeId: string;
  selectedInstanceId: string;
}

export interface DownloadTaskState {
  taskId: string;
  title: string;
  stage: string;
  completedBytes: number;
  totalBytes: number;
  completedItems: number;
  totalItems: number;
  speedBytesPerSec: number;
  percent: number;
  finished: boolean;
  failed: boolean;
  cancellable: boolean;
  errorMessage?: string;
}

export interface ModpackPickResult {
  archivePath: string;
  info: ModpackInspectInfo;
}

export interface ThemeOption {
  id: string;
  name: string;
  palette: HmclThemePalette;
}

export interface BannerMessage {
  id: number;
  level: string;
  text: string;
}

export const THEME_OPTIONS: ThemeOption[] = [
  { id: HMCL_BLUE_THEME.id, name: HMCL_BLUE_THEME.name, palette: HMCL_BLUE_THEME },
  { id: HMCL_DARK_THEME.id, name: HMCL_DARK_THEME.name, palette: HMCL_DARK_THEME },
  { id: HMCL_EMERALD_THEME.id, name: HMCL_EMERALD_THEME.name, palette: HMCL_EMERALD_THEME }
];

export function getThemePalette(themeId: string): HmclThemePalette {
  if (themeId === HMCL_DARK_THEME.id) {
    return HMCL_DARK_THEME;
  }
  if (themeId === HMCL_EMERALD_THEME.id) {
    return HMCL_EMERALD_THEME;
  }
  return HMCL_BLUE_THEME;
}

export function createDefaultLauncherSettings(): LauncherSettings {
  const settings: LauncherSettings = {
    downloadSource: DownloadSourceType.BMCLAPI,
    maxConcurrency: 4,
    defaultMaxMemoryMb: 2048,
    defaultMinMemoryMb: 512,
    defaultIsolationMode: VersionIsolationMode.ISOLATED,
    defaultRenderer: RendererBackend.GL4ES,
    defaultResolutionScale: 1.0,
    microsoftClientId: DEFAULT_MICROSOFT_CLIENT_ID,
    themeId: HMCL_BLUE_THEME.id,
    selectedInstanceId: ''
  };
  return settings;
}

interface PendingAutoLaunchPayload {
  createdAtMs: number;
  spec: LaunchSpec;
}

/**
 * Global reactive state center for the HMCL-Harmony UI.
 *
 * Holds every hmcl_core service plus @Trace UI state. All user actions are
 * implemented here and mutate real services/repositories; views only call
 * these methods and render reactive fields.
 */
@ObservedV2
export class LauncherStore {
  // ---------------------------------------------------------------------------
  // Core services
  // ---------------------------------------------------------------------------
  public hmclLogger: HmclLogger = HmclLogger.getInstance();
  public configStore: ConfigStore = new ConfigStore();
  public authRepository: AuthRepository = new AuthRepository(this.configStore);
  public offlineAuthService: OfflineAuthService = new OfflineAuthService();
  public microsoftAuthService: MicrosoftAuthService =
    new MicrosoftAuthService(DEFAULT_MICROSOFT_CLIENT_ID);
  public authlibInjectorService: AuthlibInjectorService = new AuthlibInjectorService();
  public skinService: SkinService = new SkinService(this.authRepository);
  public downloadScheduler: DownloadScheduler = new DownloadScheduler();
  public downloadProvider: IDownloadProvider =
    DownloadProviderFactory.create(DownloadSourceType.BMCLAPI);
  public versionListService: VersionListService = new VersionListService(this.downloadProvider);
  public gameRepository: GameRepository = new GameRepository('minecraft');
  public launchOptionsBuilder: LaunchOptionsBuilder = new LaunchOptionsBuilder(this.gameRepository);
  public localModManager: LocalModManager = new LocalModManager();
  public modrinthRepository: ModrinthRepository =
    new ModrinthRepository(this.downloadScheduler, this.localModManager);
  public fabricInstaller: FabricInstaller =
    new FabricInstaller('minecraft', this.downloadProvider, this.downloadScheduler);
  public gameInstallTask: GameInstallTask =
    new GameInstallTask('minecraft', this.downloadProvider, this.downloadScheduler);
  public runtimeManager: RuntimeManager = new RuntimeManager(this.configStore);
  public modpackManager: ModpackManager =
    new ModpackManager('minecraft', this.downloadProvider, this.downloadScheduler);
  public forgeInstaller: ForgeInstaller =
    new ForgeInstaller('minecraft', this.downloadProvider, this.downloadScheduler);
  public neoForgeInstaller: NeoForgeInstaller =
    new NeoForgeInstaller('minecraft', this.downloadProvider, this.downloadScheduler);

  // ---------------------------------------------------------------------------
  // Reactive global state
  // ---------------------------------------------------------------------------
  @Trace public activeTab: LauncherTab = LauncherTab.HOME;
  @Trace public previousTab: LauncherTab = LauncherTab.HOME;
  @Trace public initialized: boolean = false;
  @Trace public initializationError: string = '';
  @Trace public theme: HmclThemePalette = HMCL_BLUE_THEME;
  @Trace public settings: LauncherSettings = createDefaultLauncherSettings();

  @Trace public accounts: AccountProfile[] = [];
  @Trace public selectedAccount: AccountProfile | undefined = undefined;
  @Trace public accountSkinPaths: Record<string, string> = {};

  @Trace public gameInstances: GameInstance[] = [];
  @Trace public selectedInstance: GameInstance | undefined = undefined;
  @Trace public currentMods: LocalModInfo[] = [];
  @Trace public modsLoading: boolean = false;

  @Trace public activeDownloads: DownloadTaskState[] = [];

  @Trace public runtimeReport: RuntimeEnvironmentReport | undefined = undefined;
  @Trace public probeRefreshing: boolean = false;
  @Trace public javaRuntimes: JavaRuntimeInfo[] = [];

  @Trace public lastLaunchSpec: LaunchSpec | undefined = undefined;
  @Trace public lastLaunchResult: LaunchExecutionReport | undefined = undefined;
  @Trace public lastLaunchError: string = '';
  @Trace public launchPreviewVisible: boolean = false;
  @Trace public launchPreflightBusy: boolean = false;
  @Trace public activeGameState: string = 'idle';
  @Trace public activeGameVersionId: string = '';

  @Trace public banner: BannerMessage | undefined = undefined;

  // Version list / downloads.
  @Trace public versionManifest: VersionManifest | undefined = undefined;
  @Trace public versionListEntries: VersionSummary[] = [];
  @Trace public versionsLoading: boolean = false;

  // Microsoft login state.
  @Trace public microsoftChallenge: DeviceCodeChallenge | undefined = undefined;
  @Trace public microsoftLoginStatus: string = '';
  @Trace public microsoftLoginBusy: boolean = false;

  // Authlib-Injector login state.
  @Trace public authlibMeta: AuthlibServerMeta | undefined = undefined;
  @Trace public authlibStatus: string = '';
  @Trace public authlibBusy: boolean = false;

  // Modrinth state.
  @Trace public modrinthResults: RemoteModSummary[] = [];
  @Trace public modrinthVersions: RemoteModVersion[] = [];
  @Trace public modrinthSearchLoading: boolean = false;
  @Trace public modrinthVersionsLoading: boolean = false;
  @Trace public modrinthSelectedProjectId: string = '';

  // Logs.
  @Trace public logEntries: LogEntry[] = [];

  // Auto-download OpenJDK catalog state.
  @Trace public availableJavaDownloads: JavaRuntimeDownloadOption[] = [];
  @Trace public javaCatalogLoading: boolean = false;
  @Trace public installingJavaId: string = '';

  private filesDir: string = '';
  private minecraftDir: string = 'minecraft';
  private javaRuntimeInstaller: JavaRuntimeInstaller | undefined = undefined;
  private logSubscriptionId: number = -1;
  private logSyncTimer: number = -1;
  private bannerSequence: number = 0;
  private readonly downloadTokens: Map<string, SimpleCancellationToken> =
    new Map<string, SimpleCancellationToken>();
  private skinInFlightIds: string[] = [];
  private gameServicesProbeStarted: boolean = false;

  public constructor() {
  }

  // ---------------------------------------------------------------------------
  // Initialization and settings
  // ---------------------------------------------------------------------------

  public async initialize(filesDir: string): Promise<void> {
    if (this.initialized && this.filesDir === filesDir) {
      return;
    }
    const trimmedFilesDir: string = filesDir.trim();
    if (trimmedFilesDir.length === 0) {
      this.initializationError = '无法获取应用沙箱 filesDir，请重启应用或在真机上运行。';
      this.showBanner('error', this.initializationError);
      return;
    }
    try {
      this.filesDir = PathUtils.normalize(trimmedFilesDir);
      const bindResult: CoreResult<string> = this.configStore.bindFilesDir(this.filesDir);
      if (!bindResult.ok) {
        this.initializationError = '初始化本地配置存储失败';
        this.showBanner('error', this.initializationError);
      }
      this.minecraftDir = PathUtils.join(this.filesDir, 'minecraft');
      this.gameRepository = new GameRepository(this.minecraftDir);
      this.launchOptionsBuilder = new LaunchOptionsBuilder(this.gameRepository);
      this.runtimeManager = new RuntimeManager(this.configStore);
      this.javaRuntimeInstaller = new JavaRuntimeInstaller(
        this.filesDir,
        this.downloadScheduler,
        this.runtimeManager
      );
      await this.gameRepository.ensureDirectoryLayout();
      await this.loadSettingsAndApply();
      this.availableJavaDownloads = JavaRuntimeInstaller.buildFallbackOptions(
        this.settings.downloadSource === DownloadSourceType.BMCLAPI
      );
      if (this.logSubscriptionId < 0) {
        this.logSubscriptionId = this.hmclLogger.subscribe((entry: LogEntry): void => {
          this.onLogEntry(entry);
        });
      }
      this.refreshLogs();
      await this.refreshAccounts();
      await this.refreshInstances();
      await this.refreshMods();
      await this.refreshRuntimes();
      await this.refreshProbe();
      this.initialized = true;
      this.initializationError = '';
      this.probeGameServices();
      this.hmclLogger.info('LauncherStore', `初始化完成，游戏目录: ${this.minecraftDir}`);
    } catch (error) {
      this.initializationError = `启动器初始化失败: ${LauncherStore.describeError(error as Object)}`;
      this.showBanner('error', this.initializationError);
    }
  }

  public savePendingAutoLaunch(spec: LaunchSpec): boolean {
    if (this.filesDir.length === 0) {
      return false;
    }
    const path: string = PathUtils.join(this.filesDir, '.pending_autolaunch.json');
    const payload: PendingAutoLaunchPayload = {
      createdAtMs: Date.now(),
      spec: spec
    };
    try {
      const text: string = JSON.stringify(payload);
      const file: fs.File = fs.openSync(
        path,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
      );
      try {
        fs.writeSync(file.fd, text);
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      return true;
    } catch (error) {
      return false;
    }
  }

  public consumePendingAutoLaunch(): LaunchSpec | undefined {
    if (this.filesDir.length === 0) {
      return undefined;
    }
    const path: string = PathUtils.join(this.filesDir, '.pending_autolaunch.json');
    try {
      if (!fs.accessSync(path)) {
        return undefined;
      }
    } catch (error) {
      return undefined;
    }
    let text: string = '';
    try {
      text = fs.readTextSync(path);
    } catch (error) {
      try {
        fs.unlinkSync(path);
      } catch (unlinkError) {
      }
      return undefined;
    }
    try {
      fs.unlinkSync(path);
    } catch (error) {
      return undefined;
    }
    try {
      const payload: PendingAutoLaunchPayload = JSON.parse(text) as PendingAutoLaunchPayload;
      const ageMs: number = Date.now() - payload.createdAtMs;
      if (ageMs <= 15000 && payload.spec.javaHome.length > 0) {
        return payload.spec;
      }
    } catch (error) {
      return undefined;
    }
    return undefined;
  }

  private async probeGameServices(): Promise<void> {
    if (this.gameServicesProbeStarted) {
      return;
    }
    this.gameServicesProbeStarted = true;
    try {
      NativeRuntimeClient.probeEnvironment();
    } catch (error) {
      // The native Frame Generation probe must never block launcher startup.
    }
    try {
      const initialized: boolean = await gamePerformanceService.ensureInitialized();
      if (initialized) {
        hilog.info(0x3200, 'HHMCLRuntime', '%{public}s', '[HHMCL_GP_PROBE] init=OK');
      } else {
        const code: number = gamePerformanceService.lastInitErrorCode;
        const message: string = gamePerformanceService.lastInitErrorMessage.length > 0
          ? gamePerformanceService.lastInitErrorMessage : 'ensureInitialized failed';
        hilog.info(0x3200, 'HHMCLRuntime', '%{public}s',
          `[HHMCL_GP_PROBE] init=FAIL code=${code} msg=${message}`);
      }
    } catch (error) {
      const businessError: BusinessError = error as BusinessError;
      const code: number = businessError.code !== undefined ? businessError.code : -1;
      const message: string = businessError.message !== undefined
        ? businessError.message : String(error);
      hilog.info(0x3200, 'HHMCLRuntime', '%{public}s',
        `[HHMCL_GP_PROBE] init=FAIL code=${code} msg=${message}`);
    }
  }

  private async loadSettingsAndApply(): Promise<void> {
    const defaults: LauncherSettings = createDefaultLauncherSettings();
    const readResult: CoreResult<LauncherSettings> =
      await this.configStore.getJson<LauncherSettings>(LAUNCHER_SETTINGS_STORAGE_KEY, defaults);
    if (readResult.ok && readResult.data !== undefined) {
      this.settings = LauncherStore.normalizeSettings(readResult.data);
    } else {
      this.settings = defaults;
    }
    this.applySettingsToServices();
  }

  private async persistSettings(): Promise<void> {
    if (!this.configStore.isInitialized()) {
      return;
    }
    const result: CoreResult<boolean> =
      await this.configStore.setJson<LauncherSettings>(LAUNCHER_SETTINGS_STORAGE_KEY, this.settings);
    if (!result.ok) {
      this.hmclLogger.warn('LauncherStore', `保存启动器设置失败: ${LauncherStore.errorText(result)}`);
    }
  }

  private applySettingsToServices(): void {
    this.theme = getThemePalette(this.settings.themeId);
    appChrome.applySystemBarTheme(this.theme.isDark);
    this.downloadProvider = DownloadProviderFactory.create(this.settings.downloadSource);
    this.versionListService = new VersionListService(this.downloadProvider);
    this.gameInstallTask = new GameInstallTask(
      this.minecraftDir,
      this.downloadProvider,
      this.downloadScheduler
    );
    this.fabricInstaller = new FabricInstaller(
      this.minecraftDir,
      this.downloadProvider,
      this.downloadScheduler
    );
    this.modpackManager = new ModpackManager(
      this.minecraftDir,
      this.downloadProvider,
      this.downloadScheduler
    );
    this.forgeInstaller = new ForgeInstaller(
      this.minecraftDir,
      this.downloadProvider,
      this.downloadScheduler
    );
    this.neoForgeInstaller = new NeoForgeInstaller(
      this.minecraftDir,
      this.downloadProvider,
      this.downloadScheduler
    );
    const msConfig: MicrosoftAuthConfig = {
      clientId: this.settings.microsoftClientId,
      timeoutMs: 30000
    };
    this.microsoftAuthService = new MicrosoftAuthService(msConfig);
  }

  private static normalizeSettings(raw: LauncherSettings): LauncherSettings {
    const defaults: LauncherSettings = createDefaultLauncherSettings();
    let downloadSource: DownloadSourceType = defaults.downloadSource;
    if (raw.downloadSource === DownloadSourceType.OFFICIAL ||
      raw.downloadSource === DownloadSourceType.BMCLAPI) {
      downloadSource = raw.downloadSource;
    }
    let maxConcurrency: number = defaults.maxConcurrency;
    if (typeof raw.maxConcurrency === 'number' && raw.maxConcurrency >= 1) {
      maxConcurrency = Math.min(16, Math.floor(raw.maxConcurrency));
    }
    let defaultMaxMemoryMb: number = defaults.defaultMaxMemoryMb;
    if (typeof raw.defaultMaxMemoryMb === 'number' && raw.defaultMaxMemoryMb >= 256) {
      defaultMaxMemoryMb = Math.min(32768, Math.floor(raw.defaultMaxMemoryMb));
    }
    let defaultMinMemoryMb: number = defaults.defaultMinMemoryMb;
    if (typeof raw.defaultMinMemoryMb === 'number' && raw.defaultMinMemoryMb >= 128) {
      defaultMinMemoryMb = Math.floor(raw.defaultMinMemoryMb);
    }
    if (defaultMinMemoryMb > defaultMaxMemoryMb) {
      defaultMinMemoryMb = Math.min(defaults.defaultMinMemoryMb, defaultMaxMemoryMb);
    }
    let defaultIsolationMode: VersionIsolationMode = defaults.defaultIsolationMode;
    if (raw.defaultIsolationMode === VersionIsolationMode.SHARED ||
      raw.defaultIsolationMode === VersionIsolationMode.ISOLATED) {
      defaultIsolationMode = raw.defaultIsolationMode;
    }
    let defaultRenderer: RendererBackend = defaults.defaultRenderer;
    if (raw.defaultRenderer === RendererBackend.MOBILE_GLUES ||
      raw.defaultRenderer === RendererBackend.GL4ES ||
      raw.defaultRenderer === RendererBackend.ZINK_VULKAN) {
      defaultRenderer = raw.defaultRenderer;
    }
    let defaultResolutionScale: number = defaults.defaultResolutionScale;
    if (typeof raw.defaultResolutionScale === 'number' &&
      raw.defaultResolutionScale >= 0.35 && raw.defaultResolutionScale <= 1.0) {
      defaultResolutionScale = Math.round(raw.defaultResolutionScale * 100) / 100;
    }
    let microsoftClientId: string = defaults.microsoftClientId;
    if (typeof raw.microsoftClientId === 'string' && raw.microsoftClientId.trim().length > 0) {
      microsoftClientId = raw.microsoftClientId.trim();
    }
    let themeId: string = defaults.themeId;
    if (raw.themeId === HMCL_BLUE_THEME.id || raw.themeId === HMCL_DARK_THEME.id ||
      raw.themeId === HMCL_EMERALD_THEME.id) {
      themeId = raw.themeId;
    }
    const selectedInstanceId: string =
      typeof raw.selectedInstanceId === 'string' ? raw.selectedInstanceId : '';
    const normalized: LauncherSettings = {
      downloadSource: downloadSource,
      maxConcurrency: maxConcurrency,
      defaultMaxMemoryMb: defaultMaxMemoryMb,
      defaultMinMemoryMb: defaultMinMemoryMb,
      defaultIsolationMode: defaultIsolationMode,
      defaultRenderer: defaultRenderer,
      defaultResolutionScale: defaultResolutionScale,
      microsoftClientId: microsoftClientId,
      themeId: themeId,
      selectedInstanceId: selectedInstanceId
    };
    return normalized;
  }

  private static withSettings(
    base: LauncherSettings,
    downloadSource?: DownloadSourceType,
    maxConcurrency?: number,
    defaultMaxMemoryMb?: number,
    defaultMinMemoryMb?: number,
    defaultIsolationMode?: VersionIsolationMode,
    defaultRenderer?: RendererBackend,
    microsoftClientId?: string,
    themeId?: string,
    selectedInstanceId?: string,
    defaultResolutionScale?: number
  ): LauncherSettings {
    const next: LauncherSettings = {
      downloadSource: downloadSource !== undefined ? downloadSource : base.downloadSource,
      maxConcurrency: maxConcurrency !== undefined ? maxConcurrency : base.maxConcurrency,
      defaultMaxMemoryMb: defaultMaxMemoryMb !== undefined
        ? defaultMaxMemoryMb : base.defaultMaxMemoryMb,
      defaultMinMemoryMb: defaultMinMemoryMb !== undefined
        ? defaultMinMemoryMb : base.defaultMinMemoryMb,
      defaultIsolationMode: defaultIsolationMode !== undefined
        ? defaultIsolationMode : base.defaultIsolationMode,
      defaultRenderer: defaultRenderer !== undefined ? defaultRenderer : base.defaultRenderer,
      defaultResolutionScale: defaultResolutionScale !== undefined
        ? defaultResolutionScale : base.defaultResolutionScale,
      microsoftClientId: microsoftClientId !== undefined
        ? microsoftClientId : base.microsoftClientId,
      themeId: themeId !== undefined ? themeId : base.themeId,
      selectedInstanceId: selectedInstanceId !== undefined
        ? selectedInstanceId : base.selectedInstanceId
    };
    return next;
  }

  public async setDownloadSource(source: DownloadSourceType): Promise<void> {
    if (source !== DownloadSourceType.BMCLAPI && source !== DownloadSourceType.OFFICIAL) {
      return;
    }
    this.settings = LauncherStore.withSettings(this.settings, source);
    this.versionManifest = undefined;
    this.versionListEntries = [];
    this.applySettingsToServices();
    await this.persistSettings();
    this.showBanner('success', source === DownloadSourceType.BMCLAPI ? '下载源已切换为 BMCLAPI 镜像' : '下载源已切换为官方 Mojang 源');
  }

  public async setMaxConcurrency(value: number): Promise<void> {
    let concurrency: number = Math.floor(value);
    if (!(concurrency >= 1)) {
      concurrency = 1;
    }
    if (concurrency > 16) {
      concurrency = 16;
    }
    this.settings = LauncherStore.withSettings(this.settings, undefined, concurrency);
    await this.persistSettings();
  }

  public async setDefaultMemory(maxMemoryMb: number, minMemoryMb?: number): Promise<void> {
    let maxMemory: number = Math.floor(maxMemoryMb);
    if (!(maxMemory >= 256)) {
      maxMemory = 256;
    }
    if (maxMemory > 32768) {
      maxMemory = 32768;
    }
    let minMemory: number = minMemoryMb !== undefined
      ? Math.floor(minMemoryMb)
      : Math.min(this.settings.defaultMinMemoryMb, maxMemory);
    if (!(minMemory >= 128)) {
      minMemory = 128;
    }
    if (minMemory > maxMemory) {
      minMemory = maxMemory;
    }
    this.settings = LauncherStore.withSettings(
      this.settings,
      undefined,
      undefined,
      maxMemory,
      minMemory
    );
    await this.persistSettings();
  }

  public async setDefaultIsolationMode(mode: VersionIsolationMode): Promise<void> {
    if (mode !== VersionIsolationMode.ISOLATED && mode !== VersionIsolationMode.SHARED) {
      return;
    }
    this.settings = LauncherStore.withSettings(this.settings, undefined, undefined, undefined, undefined, mode);
    await this.persistSettings();
  }

  public async setDefaultRenderer(renderer: RendererBackend): Promise<void> {
    if (renderer !== RendererBackend.MOBILE_GLUES && renderer !== RendererBackend.GL4ES &&
      renderer !== RendererBackend.ZINK_VULKAN) {
      return;
    }
    this.settings = LauncherStore.withSettings(
      this.settings,
      undefined,
      undefined,
      undefined,
      undefined,
      undefined,
      renderer
    );
    await this.persistSettings();
  }

  public async setDefaultResolutionScale(scale: number): Promise<void> {
    let normalized: number = Math.round(scale * 100) / 100;
    if (!(normalized >= 0.35)) {
      normalized = 0.35;
    }
    if (normalized > 1.0) {
      normalized = 1.0;
    }
    this.settings = LauncherStore.withSettings(
      this.settings,
      undefined, undefined, undefined, undefined, undefined,
      undefined, undefined, undefined, undefined,
      normalized
    );
    await this.persistSettings();
  }

  public async setMicrosoftClientId(clientId: string): Promise<void> {
    const trimmed: string = clientId.trim();
    if (trimmed.length === 0) {
      this.showBanner('warning', 'Microsoft ClientId 不能为空');
      return;
    }
    this.settings = LauncherStore.withSettings(
      this.settings,
      undefined,
      undefined,
      undefined,
      undefined,
      undefined,
      undefined,
      trimmed
    );
    this.microsoftAuthService.setClientId(trimmed);
    await this.persistSettings();
    this.showBanner('success', 'Microsoft ClientId 已保存');
  }

  public async setTheme(themeId: string): Promise<void> {
    const palette: HmclThemePalette = getThemePalette(themeId);
    this.theme = palette;
    appChrome.applySystemBarTheme(palette.isDark);
    this.settings = LauncherStore.withSettings(
      this.settings,
      undefined,
      undefined,
      undefined,
      undefined,
      undefined,
      undefined,
      undefined,
      palette.id
    );
    await this.persistSettings();
  }

  // ---------------------------------------------------------------------------
  // Navigation / banner / logs
  // ---------------------------------------------------------------------------

  public navigate(tab: LauncherTab): void {
    if (tab === LauncherTab.ACCOUNTS) {
      this.openAccounts();
      return;
    }
    this.activeTab = tab;
    if (tab === LauncherTab.DOWNLOADS && this.versionManifest === undefined &&
      !this.versionsLoading) {
      this.refreshVersionList();
    }
    if (tab === LauncherTab.MODS && this.selectedInstance !== undefined) {
      this.refreshMods();
    }
  }

  public openAccounts(): void {
    if (this.activeTab !== LauncherTab.ACCOUNTS) {
      this.previousTab = this.activeTab;
    }
    this.activeTab = LauncherTab.ACCOUNTS;
  }

  public closeAccounts(): void {
    this.activeTab = this.previousTab === LauncherTab.ACCOUNTS
      ? LauncherTab.HOME
      : this.previousTab;
  }

  public showBanner(level: string, text: string): void {
    this.bannerSequence += 1;
    const seq: number = this.bannerSequence;
    const message: BannerMessage = {
      id: seq,
      level: level,
      text: text
    };
    this.banner = message;
    setTimeout(() => {
      if (this.banner !== undefined && this.banner.id === seq) {
        this.banner = undefined;
      }
    }, 3800);
  }

  public dismissBanner(): void {
    this.banner = undefined;
  }

  private onLogEntry(_entry: LogEntry): void {
    if (this.logSyncTimer >= 0) {
      return;
    }
    this.logSyncTimer = setTimeout((): void => {
      this.logSyncTimer = -1;
      this.logEntries = this.hmclLogger.getRecentLogs(200, LogLevel.DEBUG);
    }, 200);
  }

  public refreshLogs(): void {
    if (this.logSyncTimer >= 0) {
      clearTimeout(this.logSyncTimer);
      this.logSyncTimer = -1;
    }
    this.logEntries = this.hmclLogger.getRecentLogs(200, LogLevel.DEBUG);
  }

  public exportLogs(minLevel: LogLevel = LogLevel.DEBUG): string {
    return this.hmclLogger.exportText(minLevel);
  }

  // ---------------------------------------------------------------------------
  // Accounts
  // ---------------------------------------------------------------------------

  public async refreshAccounts(): Promise<void> {
    let list: AccountProfile[] = await this.authRepository.listAccounts();
    let selected: AccountProfile | undefined = undefined;
    for (const account of list) {
      if (account.selected) {
        selected = account;
        break;
      }
    }
    if (selected === undefined && list.length > 0) {
      await this.authRepository.setSelectedAccount(list[0].id);
      list = await this.authRepository.listAccounts();
      for (const account of list) {
        if (account.selected) {
          selected = account;
          break;
        }
      }
    }
    this.accounts = list;
    this.selectedAccount = selected;
    this.refreshAccountSkins();
  }

  public skinPathForAccount(accountId: string): string {
    const path: string | undefined = this.accountSkinPaths[accountId];
    return path !== undefined ? path : '';
  }

  private setAccountSkinPath(accountId: string, path: string): void {
    if (this.accountSkinPaths[accountId] === path) {
      return;
    }
    const next: Record<string, string> = {};
    for (const key of Object.keys(this.accountSkinPaths)) {
      next[key] = this.accountSkinPaths[key];
    }
    next[accountId] = path;
    this.accountSkinPaths = next;
  }

  private refreshAccountSkins(): void {
    for (const account of this.accounts) {
      if (account.type !== AccountType.OFFLINE) {
        this.refreshAccountSkin(account);
      }
    }
  }

  private async refreshAccountSkin(account: AccountProfile): Promise<void> {
    if (this.filesDir.length === 0 || account.type === AccountType.OFFLINE ||
      this.skinInFlightIds.includes(account.id)) {
      return;
    }
    this.skinInFlightIds.push(account.id);
    try {
      const skinsDir: string = PathUtils.join(this.filesDir, 'skins');
      const result: CoreResult<string> =
        await this.skinService.ensureAccountSkinCached(account, skinsDir);
      if (result.ok && result.data !== undefined && result.data.length > 0) {
        this.setAccountSkinPath(account.id, result.data);
      }
    } catch (error) {
      this.hmclLogger.warn(
        'LauncherStore',
        `刷新账号皮肤失败: ${LauncherStore.describeError(error as Object)}`
      );
    } finally {
      const index: number = this.skinInFlightIds.indexOf(account.id);
      if (index >= 0) {
        const next: string[] = this.skinInFlightIds.slice();
        next.splice(index, 1);
        this.skinInFlightIds = next;
      }
    }
  }

  public async selectAccount(accountId: string): Promise<void> {
    await this.authRepository.setSelectedAccount(accountId);
    await this.refreshAccounts();
    this.showBanner('success', '已切换当前账号');
  }

  public async createOfflineAccount(
    username: string,
    customUuid?: string
  ): Promise<CoreResult<AccountProfile>> {
    const result: CoreResult<AccountProfile> =
      this.offlineAuthService.createOfflineAccount(username, customUuid);
    if (!result.ok || result.data === undefined) {
      this.showBanner('error', `创建离线账号失败: ${LauncherStore.errorText(result)}`);
      return result;
    }
    const account: AccountProfile = result.data;
    await this.authRepository.saveAccount(account);
    await this.authRepository.setSelectedAccount(account.id);
    await this.refreshAccounts();
    this.showBanner('success', `离线账号 ${account.username} 已添加`);
    return result;
  }

  public async deleteAccount(accountId: string): Promise<void> {
    await this.authRepository.deleteAccount(accountId);
    await this.refreshAccounts();
    this.showBanner('success', '账号已删除');
  }

  public getMicrosoftLiveAuthorizeUrl(): string {
    return this.microsoftAuthService.getLiveAuthorizeUrl();
  }

  public async loginMicrosoftWithLiveCode(
    authCode: string
  ): Promise<CoreResult<AccountProfile>> {
    if (this.microsoftLoginBusy) {
      return ResultFactory.failure<AccountProfile>(
        'MS_LOGIN_BUSY',
        'Microsoft 登录正在进行中'
      );
    }
    this.microsoftLoginBusy = true;
    this.microsoftLoginStatus = '正在通过 Microsoft 验证授权码...';
    try {
      const result: CoreResult<AccountProfile> =
        await this.microsoftAuthService.loginWithLiveAuthCode(
          authCode,
          (stageText: string): void => {
            this.microsoftLoginStatus = stageText;
          }
        );
      if (result.ok && result.data !== undefined) {
        const account: AccountProfile = result.data;
        await this.authRepository.saveAccount(account);
        await this.authRepository.setSelectedAccount(account.id);
        await this.refreshAccounts();
        this.microsoftChallenge = undefined;
        this.microsoftLoginStatus = `Microsoft 登录成功：${account.username}`;
        this.showBanner('success', this.microsoftLoginStatus);
      } else {
        this.microsoftLoginStatus = `Microsoft 登录失败: ${LauncherStore.errorText(result)}`;
        this.showBanner('error', this.microsoftLoginStatus);
      }
      return result;
    } finally {
      this.microsoftLoginBusy = false;
    }
  }

  public async requestMicrosoftDeviceCode(): Promise<CoreResult<DeviceCodeChallenge>> {
    if (this.microsoftLoginBusy) {
      return ResultFactory.failure<DeviceCodeChallenge>(
        'MS_LOGIN_BUSY',
        'Microsoft 登录正在进行中'
      );
    }
    this.microsoftLoginBusy = true;
    this.microsoftLoginStatus = '正在向 Microsoft 请求设备代码...';
    const result: CoreResult<DeviceCodeChallenge> =
      await this.microsoftAuthService.requestDeviceCode();
    if (result.ok && result.data !== undefined) {
      this.microsoftChallenge = result.data;
      this.microsoftLoginStatus = '请在浏览器中输入设备代码完成 Microsoft 登录';
      this.hmclLogger.info('LauncherStore', '已获取 Microsoft Device Code');
    } else {
      this.microsoftChallenge = undefined;
      this.microsoftLoginStatus = `获取设备代码失败: ${LauncherStore.errorText(result)}`;
      this.showBanner('error', this.microsoftLoginStatus);
    }
    this.microsoftLoginBusy = false;
    return result;
  }

  public async completeMicrosoftLogin(
    challenge: DeviceCodeChallenge
  ): Promise<CoreResult<AccountProfile>> {
    this.microsoftLoginBusy = true;
    this.microsoftLoginStatus = '正在等待 Microsoft 授权...';
    const result: CoreResult<AccountProfile> =
      await this.microsoftAuthService.pollDeviceCodeAndLogin(
        challenge,
        (stageText: string): void => {
          this.microsoftLoginStatus = stageText;
        }
      );
    if (result.ok && result.data !== undefined) {
      const account: AccountProfile = result.data;
      await this.authRepository.saveAccount(account);
      await this.authRepository.setSelectedAccount(account.id);
      await this.refreshAccounts();
      this.microsoftChallenge = undefined;
      this.microsoftLoginStatus = `Microsoft 登录成功：${account.username}`;
      this.showBanner('success', this.microsoftLoginStatus);
    } else {
      this.microsoftLoginStatus = `Microsoft 登录失败: ${LauncherStore.errorText(result)}`;
      this.showBanner('error', this.microsoftLoginStatus);
    }
    this.microsoftLoginBusy = false;
    return result;
  }

  public resetMicrosoftLoginState(): void {
    if (!this.microsoftLoginBusy) {
      this.microsoftChallenge = undefined;
      this.microsoftLoginStatus = '';
    }
  }

  public async detectAuthlibServer(
    rawApiUrl: string
  ): Promise<CoreResult<AuthlibServerMeta>> {
    this.authlibBusy = true;
    this.authlibStatus = '正在检测外置登录服务器...';
    const result: CoreResult<AuthlibServerMeta> =
      await this.authlibInjectorService.fetchServerMeta(rawApiUrl);
    if (result.ok && result.data !== undefined) {
      this.authlibMeta = result.data;
      const serverName: string = result.data.serverName.length > 0
        ? result.data.serverName
        : result.data.apiRoot;
      this.authlibStatus = `已检测到外置登录服务器：${serverName}`;
      this.showBanner('success', this.authlibStatus);
    } else {
      this.authlibMeta = undefined;
      this.authlibStatus = `服务器检测失败: ${LauncherStore.errorText(result)}`;
      this.showBanner('error', this.authlibStatus);
    }
    this.authlibBusy = false;
    return result;
  }

  public async loginAuthlib(
    apiRoot: string,
    emailOrUsername: string,
    password: string
  ): Promise<CoreResult<AccountProfile[]>> {
    this.authlibBusy = true;
    this.authlibStatus = '正在登录外置登录账号...';
    const result: CoreResult<AccountProfile[]> =
      await this.authlibInjectorService.loginWithPassword(apiRoot, emailOrUsername, password);
    if (result.ok && result.data !== undefined && result.data.length > 0) {
      for (const account of result.data) {
        await this.authRepository.saveAccount(account);
      }
      await this.authRepository.setSelectedAccount(result.data[0].id);
      await this.refreshAccounts();
      this.authlibStatus = `外置登录成功，共获取 ${result.data.length} 个角色`;
      this.showBanner('success', this.authlibStatus);
    } else {
      this.authlibStatus = `外置登录失败: ${LauncherStore.errorText(result)}`;
      this.showBanner('error', this.authlibStatus);
    }
    this.authlibBusy = false;
    return result;
  }

  public resetAuthlibState(): void {
    if (!this.authlibBusy) {
      this.authlibMeta = undefined;
      this.authlibStatus = '';
    }
  }

  // ---------------------------------------------------------------------------
  // Version list / installation
  // ---------------------------------------------------------------------------

  public async refreshVersionList(): Promise<void> {
    if (this.versionsLoading) {
      return;
    }
    this.versionsLoading = true;
    const result: CoreResult<VersionManifest> = await this.versionListService.fetchManifest(true);
    if (result.ok && result.data !== undefined) {
      this.versionManifest = result.data;
      this.versionListEntries = result.data.versions;
    } else {
      this.showBanner('error', `获取版本列表失败: ${LauncherStore.errorText(result)}`);
    }
    this.versionsLoading = false;
  }

  public ensureVersionListLoaded(): void {
    if (this.versionManifest === undefined && !this.versionsLoading) {
      this.refreshVersionList();
    }
  }

  public filteredVersions(
    type: MinecraftReleaseType | undefined,
    keyword: string
  ): VersionSummary[] {
    if (this.versionManifest === undefined) {
      return [];
    }
    return this.versionListService.filterVersions(this.versionManifest, type, keyword);
  }

  public async loadFabricLoaders(mcVersion: string): Promise<CoreResult<FabricLoaderInfo[]>> {
    return await this.fabricInstaller.listFabricLoaderInfos(mcVersion);
  }

  private buildDownloadOptions(): DownloadOptions {
    const options: DownloadOptions = {
      maxConcurrency: this.settings.maxConcurrency,
      maxRetries: 2,
      timeoutMs: 30000,
      verifySha1: true
    };
    return options;
  }

  private onDownloadProgress(snapshot: ProgressSnapshot): void {
    const task: DownloadTaskState = {
      taskId: snapshot.taskId,
      title: snapshot.title,
      stage: snapshot.stage,
      completedBytes: snapshot.completedBytes,
      totalBytes: snapshot.totalBytes,
      completedItems: snapshot.completedItems,
      totalItems: snapshot.totalItems,
      speedBytesPerSec: snapshot.speedBytesPerSec,
      percent: snapshot.percent,
      finished: snapshot.finished,
      failed: snapshot.failed,
      cancellable: !snapshot.finished,
      errorMessage: snapshot.errorMessage
    };
    const next: DownloadTaskState[] = [];
    let replaced: boolean = false;
    for (const existing of this.activeDownloads) {
      if (existing.taskId === task.taskId) {
        next.push(task);
        replaced = true;
      } else {
        next.push(existing);
      }
    }
    if (!replaced) {
      next.push(task);
    }
    if (next.length > 30) {
      next.splice(0, next.length - 30);
    }
    this.activeDownloads = next;
  }

  public cancelDownload(taskId: string): void {
    const token: SimpleCancellationToken | undefined = this.downloadTokens.get(taskId);
    if (token === undefined) {
      this.showBanner('warning', '该下载任务已结束或无法取消');
      return;
    }
    token.cancel();
    const next: DownloadTaskState[] = [];
    for (const task of this.activeDownloads) {
      if (task.taskId === taskId) {
        const updated: DownloadTaskState = {
          taskId: task.taskId,
          title: task.title,
          stage: 'cancelling',
          completedBytes: task.completedBytes,
          totalBytes: task.totalBytes,
          completedItems: task.completedItems,
          totalItems: task.totalItems,
          speedBytesPerSec: 0,
          percent: task.percent,
          finished: task.finished,
          failed: task.failed,
          cancellable: false,
          errorMessage: task.errorMessage
        };
        next.push(updated);
      } else {
        next.push(task);
      }
    }
    this.activeDownloads = next;
    this.showBanner('info', '正在取消下载任务...');
  }

  public dismissDownload(taskId: string): void {
    const next: DownloadTaskState[] = [];
    for (const task of this.activeDownloads) {
      if (task.taskId !== taskId) {
        next.push(task);
      }
    }
    this.activeDownloads = next;
    this.downloadTokens.delete(taskId);
  }

  public clearFinishedDownloads(): void {
    const next: DownloadTaskState[] = [];
    for (const task of this.activeDownloads) {
      if (!task.finished) {
        next.push(task);
      } else {
        this.downloadTokens.delete(task.taskId);
      }
    }
    this.activeDownloads = next;
  }

  private async applyDefaultSettingsToNewVersion(versionId: string): Promise<void> {
    const settingsPath: string = this.gameRepository.getVersionSettingsPath(versionId);
    if (FileSystemHelper.isFileSync(settingsPath)) {
      return;
    }
    const defaults: VersionSettings = {
      versionId: versionId,
      isolationMode: this.settings.defaultIsolationMode,
      maxMemoryMb: this.settings.defaultMaxMemoryMb,
      minMemoryMb: this.settings.defaultMinMemoryMb,
      javaRuntimeId: 'auto',
    renderer: this.settings.defaultRenderer,
    extraJvmArgs: [],
    extraGameArgs: [],
    fullscreen: false
    };
    await this.gameRepository.saveVersionSettings(defaults);
  }

  public async installVanillaVersion(version: VersionSummary): Promise<CoreResult<GameInstallReport>> {
    appChrome.downloadCenterVisible = true;
    this.showBanner('info', `开始安装 Minecraft ${version.id}...`);
    this.hmclLogger.info('LauncherStore', `安装原版 Minecraft ${version.id}`);
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const result: CoreResult<GameInstallReport> =
      await this.gameInstallTask.installVersion(version, this.buildDownloadOptions(), token, progress);
    if (result.ok && result.data !== undefined) {
      await this.applyDefaultSettingsToNewVersion(version.id);
      await this.refreshInstances();
      await this.selectInstance(version.id);
      if (result.data.failedItems.length > 0) {
        this.showBanner('warning', `Minecraft ${version.id} 安装完成，但有 ${result.data.failedItems.length} 个文件失败`);
      } else {
        this.showBanner('success', `Minecraft ${version.id} 安装完成`);
      }
    } else {
      const message: string = `Minecraft ${version.id} 安装失败: ${LauncherStore.errorText(result)}`;
      this.hmclLogger.error('LauncherStore', message);
      this.showBanner('error', message);
    }
    return result;
  }

  private async ensureVanillaBaseInstalled(
    mcVersion: string,
    token: SimpleCancellationToken,
    progress: (snapshot: ProgressSnapshot) => void
  ): Promise<CoreResult<boolean>> {
    const mc: string = mcVersion.trim();
    const jsonPath: string = this.gameRepository.getVersionJsonPath(mc);
    const jarPath: string = this.gameRepository.getVersionJarPath(mc);
    const hasJson: boolean = FileSystemHelper.isFileSync(jsonPath);
    const hasJar: boolean = FileSystemHelper.isFileSync(jarPath);
    let jsonCorruptOrDerived: boolean = false;
    if (hasJson) {
      const readResult: CoreResult<string> = await FileSystemHelper.readText(jsonPath);
      if (!readResult.ok || readResult.data === undefined) {
        jsonCorruptOrDerived = true;
      } else {
        try {
          const parsed: MinecraftVersionJson = JSON.parse(readResult.data) as MinecraftVersionJson;
          const parent: string = parsed !== undefined && parsed !== null &&
            parsed.inheritsFrom !== undefined
            ? parsed.inheritsFrom.trim()
            : '';
          if (parsed === undefined || parsed === null || parent.length > 0) {
            jsonCorruptOrDerived = true;
          } else if (hasJar) {
            let baseComplete: boolean = true;
            if (parsed.assetIndex !== undefined && parsed.assetIndex !== null &&
              typeof parsed.assetIndex.id === 'string' && parsed.assetIndex.id.trim().length > 0) {
              const indexPath: string = PathUtils.join(
                this.minecraftDir, 'assets', 'indexes', parsed.assetIndex.id.trim() + '.json'
              );
              if (!FileSystemHelper.isFileSync(indexPath)) {
                baseComplete = false;
              }
            }
            if (baseComplete && parsed.libraries !== undefined && Array.isArray(parsed.libraries)) {
              const librariesDir: string = PathUtils.join(this.minecraftDir, 'libraries');
              for (const lib of parsed.libraries) {
                if (lib === undefined || lib === null) {
                  continue;
                }
                if (lib.rules !== undefined && Array.isArray(lib.rules) && lib.rules.length > 0) {
                  continue;
                }
                const artifactPath: string = lib.downloads !== undefined &&
                  lib.downloads !== null && lib.downloads.artifact !== undefined &&
                  lib.downloads.artifact !== null && typeof lib.downloads.artifact.path === 'string'
                  ? lib.downloads.artifact.path.trim()
                  : '';
                if (artifactPath.length > 0) {
                  const fullLibPath: string = PathUtils.join(librariesDir, artifactPath);
                  if (!FileSystemHelper.isFileSync(fullLibPath)) {
                    baseComplete = false;
                    break;
                  }
                }
              }
            }
            if (baseComplete) {
              return ResultFactory.success<boolean>(true);
            }
          }
        } catch (error) {
          jsonCorruptOrDerived = true;
        }
      }
    }
    if (jsonCorruptOrDerived) {
      await FileSystemHelper.removeRecursive(jsonPath);
    }
    if (this.versionListEntries.length === 0) {
      await this.refreshVersionList();
    }
    let summary: VersionSummary | undefined = undefined;
    for (const item of this.versionListEntries) {
      if (item.id === mc) {
        summary = item;
        break;
      }
    }
    if (summary === undefined) {
      return ResultFactory.failure<boolean>(
        'VANILLA_BASE_NOT_FOUND',
        `未在版本清单中找到基础原版 Minecraft ${mc}，请刷新版本列表后重试`
      );
    }
    this.showBanner('info', `正在自动补全基础原版 Minecraft ${mc}...`);
    const baseResult: CoreResult<GameInstallReport> =
      await this.gameInstallTask.installVersion(summary, this.buildDownloadOptions(), token, progress);
    if (!baseResult.ok) {
      return ResultFactory.failure<boolean>(
        baseResult.error !== undefined ? baseResult.error.code : 'VANILLA_BASE_INSTALL_FAILED',
        baseResult.error !== undefined ? baseResult.error.message : `自动补全基础原版 Minecraft ${mc} 失败`,
        baseResult.error !== undefined ? baseResult.error.detail : undefined
      );
    }
    await this.applyDefaultSettingsToNewVersion(mc);
    return ResultFactory.success<boolean>(true);
  }

  public async installFabricVersion(
    mcVersion: string,
    loaderVersion: string,
    customInstanceName?: string
  ): Promise<CoreResult<FabricInstallReport>> {
    const mc: string = mcVersion.trim();
    const defaultVersionId: string = this.fabricInstaller.getDefaultVersionId(mc, loaderVersion);
    let versionId: string = this.resolveNamedInstanceId(
      customInstanceName !== undefined ? customInstanceName : '', defaultVersionId);
    if (versionId === mc) {
      versionId = this.resolveNamedInstanceId('', defaultVersionId);
    }
    appChrome.downloadCenterVisible = true;
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const baseCheck: CoreResult<boolean> = await this.ensureVanillaBaseInstalled(mc, token, progress);
    if (!baseCheck.ok) {
      const msg: string = `Fabric 安装失败: ${LauncherStore.errorText(baseCheck)}`;
      this.showBanner('error', msg);
      return ResultFactory.failure<FabricInstallReport>(
        baseCheck.error !== undefined ? baseCheck.error.code : 'VANILLA_BASE_INSTALL_FAILED',
        baseCheck.error !== undefined ? baseCheck.error.message : msg,
        baseCheck.error !== undefined ? baseCheck.error.detail : undefined
      );
    }
    this.showBanner('info', `开始安装 Fabric ${loaderVersion} (Minecraft ${mc})...`);
    const result: CoreResult<FabricInstallReport> =
      await this.fabricInstaller.installFabric(mc, loaderVersion, versionId, token, progress);
    if (result.ok && result.data !== undefined) {
      await this.applyDefaultSettingsToNewVersion(result.data.versionId);
      await this.refreshInstances();
      await this.selectInstance(result.data.versionId);
      if (result.data.failedItems.length > 0) {
        this.showBanner('warning', `Fabric ${loaderVersion} 安装完成，但有 ${result.data.failedItems.length} 个依赖库失败`);
      } else {
        this.showBanner('success', `Fabric ${loaderVersion} 安装完成`);
      }
    } else {
      this.showBanner('error', `Fabric 安装失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  public async installVanillaVersionNamed(
    version: VersionSummary,
    customInstanceName: string
  ): Promise<CoreResult<GameInstallReport>> {
    const desiredId: string = this.resolveNamedInstanceId(customInstanceName, version.id);
    const baseResult: CoreResult<GameInstallReport> = await this.installVanillaVersion(version);
    if (!baseResult.ok || desiredId === version.id) {
      return baseResult;
    }
    const cloneResult: CoreResult<boolean> =
      await this.cloneVanillaInstance(version.id, desiredId);
    if (!cloneResult.ok) {
      const message: string = `创建实例 ${desiredId} 失败: ${LauncherStore.errorText(cloneResult)}`;
      this.showBanner('error', message);
      return ResultFactory.failure<GameInstallReport>(
        'VANILLA_INSTANCE_CLONE_FAILED',
        message,
        cloneResult.error !== undefined ? cloneResult.error.detail : undefined
      );
    }
    await this.applyDefaultSettingsToNewVersion(desiredId);
    await this.refreshInstances();
    await this.selectInstance(desiredId);
    this.showBanner('success', `已创建实例 ${desiredId} (Minecraft ${version.id})`);
    return baseResult;
  }

  public async loadForgeVersions(mcVersion: string): Promise<CoreResult<string[]>> {
    return await this.forgeInstaller.listForgeVersions(mcVersion);
  }

  public async loadNeoForgeVersions(mcVersion: string): Promise<CoreResult<string[]>> {
    return await this.neoForgeInstaller.listNeoForgeVersions(mcVersion);
  }

  public async installForgeVersion(
    mcVersion: string,
    loaderVersion: string,
    customInstanceName: string = ''
  ): Promise<CoreResult<ForgeInstallReport>> {
    const mc: string = mcVersion.trim();
    const defaultVersionId: string =
      this.forgeInstaller.getDefaultVersionId(mc, loaderVersion);
    let versionId: string = this.resolveNamedInstanceId(customInstanceName, defaultVersionId);
    if (versionId === mc) {
      versionId = this.resolveNamedInstanceId('', defaultVersionId);
    }
    appChrome.downloadCenterVisible = true;
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const baseCheck: CoreResult<boolean> = await this.ensureVanillaBaseInstalled(mc, token, progress);
    if (!baseCheck.ok) {
      const msg: string = `Forge 安装失败: ${LauncherStore.errorText(baseCheck)}`;
      this.showBanner('error', msg);
      return ResultFactory.failure<ForgeInstallReport>(
        baseCheck.error !== undefined ? baseCheck.error.code : 'VANILLA_BASE_INSTALL_FAILED',
        baseCheck.error !== undefined ? baseCheck.error.message : msg,
        baseCheck.error !== undefined ? baseCheck.error.detail : undefined
      );
    }
    this.showBanner('info', `开始安装 Forge ${loaderVersion} (Minecraft ${mc})...`);
    const result: CoreResult<ForgeInstallReport> =
      await this.forgeInstaller.installForge(mc, loaderVersion, versionId, token, progress);
    if (result.ok && result.data !== undefined) {
      await this.applyDefaultSettingsToNewVersion(result.data.versionId);
      await this.refreshInstances();
      await this.selectInstance(result.data.versionId);
      if (result.data.failedItems.length > 0) {
        this.showBanner('warning',
          `Forge ${loaderVersion} 安装完成，但有 ${result.data.failedItems.length} 个文件失败`);
      } else {
        this.showBanner('success', `Forge ${loaderVersion} 安装完成`);
      }
    } else {
      this.showBanner('error', `Forge 安装失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  public async installNeoForgeVersion(
    mcVersion: string,
    loaderVersion: string,
    customInstanceName: string = ''
  ): Promise<CoreResult<NeoForgeInstallReport>> {
    const mc: string = mcVersion.trim();
    const defaultVersionId: string =
      this.neoForgeInstaller.getDefaultVersionId(mc, loaderVersion);
    let versionId: string = this.resolveNamedInstanceId(customInstanceName, defaultVersionId);
    if (versionId === mc) {
      versionId = this.resolveNamedInstanceId('', defaultVersionId);
    }
    appChrome.downloadCenterVisible = true;
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const baseCheck: CoreResult<boolean> = await this.ensureVanillaBaseInstalled(mc, token, progress);
    if (!baseCheck.ok) {
      const msg: string = `NeoForge 安装失败: ${LauncherStore.errorText(baseCheck)}`;
      this.showBanner('error', msg);
      return ResultFactory.failure<NeoForgeInstallReport>(
        baseCheck.error !== undefined ? baseCheck.error.code : 'VANILLA_BASE_INSTALL_FAILED',
        baseCheck.error !== undefined ? baseCheck.error.message : msg,
        baseCheck.error !== undefined ? baseCheck.error.detail : undefined
      );
    }
    this.showBanner('info', `开始安装 NeoForge ${loaderVersion} (Minecraft ${mc})...`);
    const result: CoreResult<NeoForgeInstallReport> =
      await this.neoForgeInstaller.installNeoForge(
        mc, loaderVersion, versionId, token, progress);
    if (result.ok && result.data !== undefined) {
      await this.applyDefaultSettingsToNewVersion(result.data.versionId);
      await this.refreshInstances();
      await this.selectInstance(result.data.versionId);
      if (result.data.failedItems.length > 0) {
        this.showBanner('warning',
          `NeoForge ${loaderVersion} 安装完成，但有 ${result.data.failedItems.length} 个文件失败`);
      } else {
        this.showBanner('success', `NeoForge ${loaderVersion} 安装完成`);
      }
    } else {
      this.showBanner('error', `NeoForge 安装失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  private sanitizeNewInstanceName(rawName: string, fallback: string): string {
    const raw: string = rawName.trim();
    if (raw.length === 0) {
      return fallback;
    }
    let cleaned: string = '';
    for (let i: number = 0; i < raw.length; i++) {
      const ch: string = raw.charAt(i);
      if (ch === '/' || ch === '\\' || ch === '\0') {
        cleaned += '-';
      } else {
        cleaned += ch;
      }
    }
    cleaned = cleaned.trim();
    if (cleaned.length > 64) {
      cleaned = cleaned.substring(0, 64).trim();
    }
    if (!GameInstallTask.isSafeVersionId(cleaned)) {
      return fallback;
    }
    return cleaned;
  }

  private instanceIdExists(id: string): boolean {
    return FileSystemHelper.existsSync(this.gameRepository.getVersionDir(id));
  }

  private resolveNamedInstanceId(instanceName: string, defaultId: string): string {
    const trimmed: string = instanceName.trim();
    if (trimmed.length === 0) {
      return defaultId;
    }
    const base: string = this.sanitizeNewInstanceName(trimmed, defaultId);
    if (base === defaultId || !this.instanceIdExists(base)) {
      return base;
    }
    let counter: number = 2;
    while (counter < 1000) {
      const suffix: string = '-' + counter.toString();
      let head: string = base;
      if (head.length + suffix.length > 64) {
        head = head.substring(0, 64 - suffix.length).trim();
      }
      const candidate: string = head + suffix;
      if (!this.instanceIdExists(candidate)) {
        return candidate;
      }
      counter++;
    }
    return base + '-' + Date.now().toString();
  }

  private async cloneVanillaInstance(
    baseId: string,
    targetId: string
  ): Promise<CoreResult<boolean>> {
    const baseDir: string = this.gameRepository.getVersionDir(baseId);
    const targetDir: string = this.gameRepository.getVersionDir(targetId);
    const sourceJson: string = PathUtils.join(baseDir, baseId + '.json');
    const sourceJar: string = PathUtils.join(baseDir, baseId + '.jar');
    const targetJson: string = PathUtils.join(targetDir, targetId + '.json');
    const targetJar: string = PathUtils.join(targetDir, targetId + '.jar');
    if (!FileSystemHelper.isFileSync(sourceJson) || !FileSystemHelper.isFileSync(sourceJar)) {
      return ResultFactory.failure<boolean>(
        'VANILLA_INSTANCE_SOURCE_MISSING',
        `原版 Minecraft ${baseId} 的主体文件不完整，无法创建自定义实例`
      );
    }
    const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(targetDir);
    if (!dirResult.ok) {
      return dirResult;
    }
    const readResult: CoreResult<string> = await FileSystemHelper.readText(sourceJson);
    if (!readResult.ok || readResult.data === undefined) {
      return ResultFactory.failure<boolean>(
        'VANILLA_INSTANCE_JSON_READ_FAILED',
        `读取原版版本 JSON 失败: ${sourceJson}`
      );
    }
    try {
      const parsed: MinecraftVersionJson = JSON.parse(readResult.data) as MinecraftVersionJson;
      parsed.id = targetId;
      const writeResult: CoreResult<boolean> =
        await FileSystemHelper.writeText(targetJson, JSON.stringify(parsed));
      if (!writeResult.ok) {
        return writeResult;
      }
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'VANILLA_INSTANCE_JSON_WRITE_FAILED',
        `写入实例版本 JSON 失败: ${targetJson}`,
        LauncherStore.describeError(error as Object)
      );
    }
    return await FileSystemHelper.copyFile(sourceJar, targetJar, true);
  }

  // ---------------------------------------------------------------------------
  // Modpack import / export
  // ---------------------------------------------------------------------------

  private uriFileName(uri: string): string {
    let rawName: string = uri;
    const slashIndex: number = rawName.lastIndexOf('/');
    if (slashIndex >= 0) {
      rawName = rawName.substring(slashIndex + 1);
    }
    const queryIndex: number = rawName.indexOf('?');
    if (queryIndex >= 0) {
      rawName = rawName.substring(0, queryIndex);
    }
    try {
      rawName = decodeURIComponent(rawName);
    } catch (error) {
      // Keep the raw basename when the URI has malformed escapes.
    }
    return PathUtils.basename(rawName);
  }

  private async copyUriToLocalFile(uri: string, targetPath: string): Promise<boolean> {
    let sourceFile: fs.File | undefined = undefined;
    let targetFile: fs.File | undefined = undefined;
    try {
      sourceFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      if (FileSystemHelper.existsSync(targetPath)) {
        try {
          fs.unlinkSync(targetPath);
        } catch (error) {
          // Overwrite below.
        }
      }
      targetFile = fs.openSync(
        targetPath,
        fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY
      );
      const copyBuffer: ArrayBuffer = new ArrayBuffer(512 * 1024);
      let readCount: number = 0;
      do {
        readCount = await fs.read(sourceFile.fd, copyBuffer);
        if (readCount > 0) {
          let written: number = 0;
          while (written < readCount) {
            const chunk: ArrayBuffer = (written === 0 && readCount === copyBuffer.byteLength)
              ? copyBuffer
              : copyBuffer.slice(written, readCount);
            const count: number = await fs.write(targetFile.fd, chunk);
            if (count <= 0) {
              throw new Error('写入临时整合包文件失败');
            }
            written += count;
          }
        }
      } while (readCount > 0);
      return true;
    } catch (error) {
      return false;
    } finally {
      if (targetFile !== undefined) {
        try {
          fs.closeSync(targetFile);
        } catch (error) {
          // Best effort.
        }
      }
      if (sourceFile !== undefined) {
        try {
          fs.closeSync(sourceFile);
        } catch (error) {
          // Best effort.
        }
      }
    }
  }

  private async writeLocalFileToUri(sourcePath: string, uri: string): Promise<boolean> {
    let sourceFile: fs.File | undefined = undefined;
    let targetFile: fs.File | undefined = undefined;
    try {
      sourceFile = fs.openSync(sourcePath, fs.OpenMode.READ_ONLY);
      targetFile = fs.openSync(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      const copyBuffer: ArrayBuffer = new ArrayBuffer(512 * 1024);
      let readCount: number = 0;
      do {
        readCount = await fs.read(sourceFile.fd, copyBuffer);
        if (readCount > 0) {
          let written: number = 0;
          while (written < readCount) {
            const chunk: ArrayBuffer = (written === 0 && readCount === copyBuffer.byteLength)
              ? copyBuffer
              : copyBuffer.slice(written, readCount);
            const count: number = await fs.write(targetFile.fd, chunk);
            if (count <= 0) {
              throw new Error('写入导出整合包文件失败');
            }
            written += count;
          }
        }
      } while (readCount > 0);
      return true;
    } catch (error) {
      return false;
    } finally {
      if (targetFile !== undefined) {
        try {
          fs.closeSync(targetFile);
        } catch (error) {
          // Best effort.
        }
      }
      if (sourceFile !== undefined) {
        try {
          fs.closeSync(sourceFile);
        } catch (error) {
          // Best effort.
        }
      }
    }
  }

  private sanitizeArchiveFileBase(input: string, fallback: string): string {
    const trimmed: string = input.trim();
    const source: string = trimmed.length > 0 ? trimmed : fallback;
    let cleaned: string = '';
    for (let i: number = 0; i < source.length; i++) {
      const ch: string = source.charAt(i);
      if (ch === '/' || ch === '\\' || ch === ':' || ch === '*' || ch === '?' ||
        ch === '"' || ch === '<' || ch === '>' || ch === '|' || ch === '\0') {
        cleaned += '-';
      } else {
        cleaned += ch;
      }
    }
    cleaned = cleaned.trim();
    if (cleaned.length === 0) {
      cleaned = fallback;
    }
    return cleaned;
  }

  public async pickModpackArchive(
    context: common.Context
  ): Promise<CoreResult<ModpackPickResult | undefined>> {
    if (this.filesDir.length === 0) {
      return ResultFactory.failure<ModpackPickResult | undefined>(
        'MODPACK_NOT_READY',
        '启动器尚未初始化，请稍后重试'
      );
    }
    try {
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        return ResultFactory.success<ModpackPickResult | undefined>(undefined);
      }
      const safeName: string = this.uriFileName(uris[0]);
      const lowerName: string = safeName.toLowerCase();
      if (!lowerName.endsWith('.zip') && !lowerName.endsWith('.mrpack')) {
        return ResultFactory.failure<ModpackPickResult | undefined>(
          'MODPACK_INVALID_FILE',
          '请选择 .zip 或 .mrpack 整合包文件'
        );
      }
      const tempDir: string = PathUtils.join(this.filesDir, '.modpack_import');
      const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(tempDir);
      if (!dirResult.ok) {
        return ResultFactory.failure<ModpackPickResult | undefined>(
          'MODPACK_TEMP_DIR_FAILED',
          '无法创建整合包临时目录'
        );
      }
      const tempPath: string = PathUtils.join(tempDir, Date.now().toString() + '-' + safeName);
      this.showBanner('info', '正在读取整合包文件...');
      if (!(await this.copyUriToLocalFile(uris[0], tempPath))) {
        try {
          if (FileSystemHelper.existsSync(tempPath)) {
            fs.unlinkSync(tempPath);
          }
        } catch (error) {
          // Best effort cleanup.
        }
        return ResultFactory.failure<ModpackPickResult | undefined>(
          'MODPACK_ARCHIVE_COPY_FAILED',
          '读取所选整合包文件失败'
        );
      }
      const inspectResult: CoreResult<ModpackInspectInfo> =
        await this.modpackManager.inspectModpack(tempPath);
      if (!inspectResult.ok || inspectResult.data === undefined) {
        try {
          if (FileSystemHelper.existsSync(tempPath)) {
            fs.unlinkSync(tempPath);
          }
        } catch (error) {
          // Best effort cleanup.
        }
        return ResultFactory.failure<ModpackPickResult | undefined>(
          inspectResult.error !== undefined ? inspectResult.error.code : 'MODPACK_INSPECT_FAILED',
          inspectResult.error !== undefined ? inspectResult.error.message : '解析整合包失败',
          inspectResult.error !== undefined ? inspectResult.error.detail : undefined
        );
      }
      const picked: ModpackPickResult = {
        archivePath: tempPath,
        info: inspectResult.data
      };
      return ResultFactory.success<ModpackPickResult | undefined>(picked);
    } catch (error) {
      return ResultFactory.failure<ModpackPickResult | undefined>(
        'MODPACK_PICKER_FAILED',
        '选择整合包文件失败',
        LauncherStore.describeError(error as Object)
      );
    }
  }

  private async applyImportedInstanceSettings(instanceId: string): Promise<void> {
    const current: VersionSettings = await this.gameRepository.getVersionSettings(instanceId);
    const isolated: VersionSettings = {
      versionId: instanceId,
      isolationMode: VersionIsolationMode.ISOLATED,
      maxMemoryMb: current.maxMemoryMb,
      minMemoryMb: current.minMemoryMb,
      javaRuntimeId: current.javaRuntimeId,
      renderer: current.renderer,
      extraJvmArgs: current.extraJvmArgs.slice(),
      extraGameArgs: current.extraGameArgs.slice(),
      fullscreen: current.fullscreen
    };
    if (current.resolutionScale !== undefined) {
      isolated.resolutionScale = current.resolutionScale;
    }
    if (current.notes !== undefined) {
      isolated.notes = current.notes;
    }
    await this.gameRepository.saveVersionSettings(isolated);
  }

  public async importModpackArchive(
    archivePath: string,
    customInstanceName: string
  ): Promise<CoreResult<ModpackImportReport>> {
    appChrome.downloadCenterVisible = true;
    this.showBanner('info', '开始导入整合包...');
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const result: CoreResult<ModpackImportReport> =
      await this.modpackManager.importModpack(archivePath, customInstanceName, token, progress);
    if (result.ok && result.data !== undefined) {
      const report: ModpackImportReport = result.data;
      try {
        await this.applyImportedInstanceSettings(report.instanceId);
      } catch (error) {
        this.hmclLogger.warn(
          'LauncherStore',
          `设置整合包实例隔离模式失败: ${LauncherStore.describeError(error as Object)}`
        );
      }
      await this.refreshInstances();
      await this.selectInstance(report.instanceId);
      await this.refreshMods();
      let message: string = `整合包导入完成：下载 ${report.downloadedFiles} 个文件，复制 ${report.overridesCopied} 个覆盖文件`;
      if (report.skippedRemoteFiles > 0) {
        message += `，${report.skippedRemoteFiles} 个远程文件未能自动下载`;
      }
      if (report.failedFiles > 0) {
        this.showBanner('warning', message + `，${report.failedFiles} 个文件失败`);
      } else {
        this.showBanner('success', message);
      }
      const importTempRoot: string = PathUtils.join(this.filesDir, '.modpack_import');
      if (PathUtils.isWithin(importTempRoot, archivePath)) {
        try {
          if (FileSystemHelper.existsSync(archivePath)) {
            fs.unlinkSync(archivePath);
          }
        } catch (error) {
          // Best effort cleanup.
        }
      }
    } else {
      const message: string = `整合包导入失败: ${LauncherStore.errorText(result)}`;
      this.hmclLogger.error('LauncherStore', message);
      this.showBanner('error', message);
    }
    return result;
  }

  public async exportModpackArchive(
    instance: GameInstance,
    options: ModpackExportOptions,
    context: common.Context
  ): Promise<CoreResult<string>> {
    if (this.filesDir.length === 0) {
      return ResultFactory.failure<string>('MODPACK_NOT_READY', '启动器尚未初始化，请稍后重试');
    }
    const ext: string = options.format === 'mrpack' ? '.mrpack' : '.zip';
    const rawBase: string = this.sanitizeArchiveFileBase(options.name, instance.id);
    let fileBase: string = rawBase;
    if (options.version.trim().length > 0) {
      fileBase += '-' + this.sanitizeArchiveFileBase(options.version, '1.0.0');
    }
    const fileName: string = fileBase + ext;
    const tempDir: string = PathUtils.join(this.filesDir, '.modpack_export');
    try {
      const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(tempDir);
      if (!dirResult.ok) {
        return ResultFactory.failure<string>('MODPACK_EXPORT_TEMP_DIR_FAILED', '无法创建导出临时目录');
      }
      const tempPath: string = PathUtils.join(tempDir, Date.now().toString() + '-' + fileName);
      const exportResult: CoreResult<string> =
        await this.modpackManager.exportModpack(instance, options, tempPath);
      if (!exportResult.ok || exportResult.data === undefined) {
        return ResultFactory.failure<string>(
          exportResult.error !== undefined ? exportResult.error.code : 'MODPACK_EXPORT_FAILED',
          exportResult.error !== undefined ? exportResult.error.message : '组装整合包失败',
          exportResult.error !== undefined ? exportResult.error.detail : undefined
        );
      }
      let uris: string[] = [];
      try {
        const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
        saveOptions.newFileNames = [fileName];
        saveOptions.fileSuffixChoices = [ext];
        const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
        uris = await documentPicker.save(saveOptions);
      } catch (error) {
        await this.removeTempExportFile(tempPath);
        return ResultFactory.failure<string>(
          'MODPACK_EXPORT_PICKER_FAILED',
          '选择导出保存位置失败',
          LauncherStore.describeError(error as Object)
        );
      }
      if (uris.length === 0) {
        await this.removeTempExportFile(tempPath);
        return ResultFactory.failure<string>('MODPACK_EXPORT_CANCELLED', '已取消保存');
      }
      if (!(await this.writeLocalFileToUri(tempPath, uris[0]))) {
        await this.removeTempExportFile(tempPath);
        return ResultFactory.failure<string>(
          'MODPACK_EXPORT_WRITE_FAILED',
          '将整合包写入所选位置失败'
        );
      }
      await this.removeTempExportFile(tempPath);
      this.showBanner('success', `整合包已导出: ${fileName}`);
      return ResultFactory.success<string>(uris[0]);
    } catch (error) {
      return ResultFactory.failure<string>(
        'MODPACK_EXPORT_FAILED',
        '导出整合包失败',
        LauncherStore.describeError(error as Object)
      );
    }
  }

  private async removeTempExportFile(path: string): Promise<void> {
    try {
      await FileSystemHelper.removeRecursive(path);
    } catch (error) {
      // Temporary file cleanup is best effort.
    }
  }

  // ---------------------------------------------------------------------------
  // Installed game instances
  // ---------------------------------------------------------------------------

  public async refreshInstances(): Promise<void> {
    try {
      this.gameInstances = await this.gameRepository.listInstances();
    } catch (error) {
      this.gameInstances = [];
    }
    let chosen: GameInstance | undefined = undefined;
    if (this.settings.selectedInstanceId.length > 0) {
      for (const instance of this.gameInstances) {
        if (instance.id === this.settings.selectedInstanceId) {
          chosen = instance;
          break;
        }
      }
    }
    if (chosen === undefined && this.gameInstances.length > 0) {
      chosen = this.gameInstances[0];
    }
    this.selectedInstance = chosen;
    const chosenId: string = chosen !== undefined ? chosen.id : '';
    if (this.settings.selectedInstanceId !== chosenId) {
      this.settings = LauncherStore.withSettings(
        this.settings,
        undefined, undefined, undefined, undefined, undefined, undefined, undefined,
        undefined,
        chosenId
      );
      await this.persistSettings();
    }
  }

  public async selectInstance(instanceId: string): Promise<boolean> {
    let target: GameInstance | undefined = undefined;
    for (const instance of this.gameInstances) {
      if (instance.id === instanceId) {
        target = instance;
        break;
      }
    }
    if (target === undefined) {
      return false;
    }
    this.selectedInstance = target;
    this.settings = LauncherStore.withSettings(
      this.settings,
      undefined, undefined, undefined, undefined, undefined, undefined, undefined,
      undefined,
      target.id
    );
    await this.persistSettings();
    await this.refreshMods();
    return true;
  }

  public async updateVersionSettings(settings: VersionSettings): Promise<CoreResult<boolean>> {
    if (!FileSystemHelper.isDirectorySync(this.gameRepository.getVersionDir(settings.versionId))) {
      const message: string = `版本不存在: ${settings.versionId}`;
      this.showBanner('error', message);
      return ResultFactory.failure<boolean>('VERSION_NOT_FOUND', message);
    }
    await this.gameRepository.saveVersionSettings(settings);
    await this.refreshInstances();
    await this.refreshMods();
    this.showBanner('success', `版本 ${settings.versionId} 设置已保存`);
    return ResultFactory.success<boolean>(true);
  }

  public async deleteInstance(versionId: string): Promise<CoreResult<boolean>> {
    const result: CoreResult<boolean> = await this.gameRepository.deleteInstance(versionId);
    if (result.ok && result.data === true) {
      await this.refreshInstances();
      await this.refreshMods();
      this.showBanner('success', `已删除版本 ${versionId}`);
    } else if (!result.ok) {
      this.showBanner('error', `删除版本失败: ${LauncherStore.errorText(result)}`);
    } else {
      this.showBanner('warning', `版本不存在: ${versionId}`);
    }
    return result;
  }

  public async refreshMods(): Promise<void> {
    if (this.selectedInstance === undefined) {
      this.currentMods = [];
      return;
    }
    this.modsLoading = true;
    const modsDir: string = PathUtils.join(this.selectedInstance.gameDir, 'mods');
    const result: CoreResult<LocalModInfo[]> = await this.localModManager.scanMods(modsDir);
    if (result.ok && result.data !== undefined) {
      this.currentMods = result.data;
    } else {
      this.currentMods = [];
      this.showBanner('error', `扫描 Mod 失败: ${LauncherStore.errorText(result)}`);
    }
    this.modsLoading = false;
  }

  public async setModEnabled(mod: LocalModInfo, enabled: boolean): Promise<CoreResult<LocalModInfo>> {
    const result: CoreResult<LocalModInfo> = await this.localModManager.setModEnabled(mod, enabled);
    if (result.ok) {
      await this.refreshMods();
      await this.refreshInstances();
      this.showBanner('success', enabled ? `已启用 ${mod.displayName}` : `已禁用 ${mod.displayName}`);
    } else {
      this.showBanner('error', `切换 Mod 状态失败: ${LauncherStore.errorText(result)}`);
      await this.refreshMods();
    }
    return result;
  }

  public async deleteMod(mod: LocalModInfo): Promise<CoreResult<boolean>> {
    const result: CoreResult<boolean> = await this.localModManager.deleteMod(mod);
    if (result.ok) {
      await this.refreshMods();
      await this.refreshInstances();
      this.showBanner('success', `已删除 Mod ${mod.displayName}`);
    } else {
      this.showBanner('error', `删除 Mod 失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  public getSelectedModsDir(): string {
    if (this.selectedInstance === undefined) {
      return '';
    }
    return PathUtils.join(this.selectedInstance.gameDir, 'mods');
  }

  public async importModFromSandboxPath(sourcePath: string): Promise<CoreResult<LocalModInfo>> {
    if (this.selectedInstance === undefined) {
      const message: string = '请先选择或安装一个游戏版本';
      this.showBanner('warning', message);
      return ResultFactory.failure<LocalModInfo>('NO_SELECTED_INSTANCE', message);
    }
    const modsDir: string = this.getSelectedModsDir();
    const result: CoreResult<LocalModInfo> =
      await this.localModManager.importModFile(sourcePath, modsDir);
    if (result.ok) {
      await this.refreshMods();
      await this.refreshInstances();
      this.showBanner('success', `已导入 Mod ${result.data !== undefined ? result.data.fileName : ''}`);
    } else {
      this.showBanner('error', `导入 Mod 失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  public async importModFromUri(uri: string): Promise<CoreResult<LocalModInfo>> {
    if (this.selectedInstance === undefined) {
      const message: string = '请先选择或安装一个游戏版本';
      this.showBanner('warning', message);
      return ResultFactory.failure<LocalModInfo>('NO_SELECTED_INSTANCE', message);
    }
    let rawName: string = uri;
    const slashIndex: number = rawName.lastIndexOf('/');
    if (slashIndex >= 0) {
      rawName = rawName.substring(slashIndex + 1);
    }
    const queryIndex: number = rawName.indexOf('?');
    if (queryIndex >= 0) {
      rawName = rawName.substring(0, queryIndex);
    }
    try {
      rawName = decodeURIComponent(rawName);
    } catch (error) {
      // Keep raw basename if URI contains malformed escapes.
    }
    const safeName: string = PathUtils.basename(rawName);
    const lowerName: string = safeName.toLowerCase();
    if (!lowerName.endsWith('.jar') && !lowerName.endsWith('.jar.disabled')) {
      const message: string = '只能导入 .jar 或 .jar.disabled 文件';
      this.showBanner('warning', message);
      return ResultFactory.failure<LocalModInfo>('MOD_INVALID_FILE', message);
    }
    const tempDir: string = PathUtils.join(this.filesDir, '.mod_import');
    const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(tempDir);
    if (!dirResult.ok) {
      return ResultFactory.failure<LocalModInfo>(
        'MOD_TEMP_DIR_FAILED',
        '无法创建临时导入目录'
      );
    }
    const tempPath: string = PathUtils.join(tempDir, safeName);
    const copied: boolean = await this.copyUriToLocalFile(uri, tempPath);
    if (!copied) {
      try {
        if (FileSystemHelper.existsSync(tempPath)) {
          fs.unlinkSync(tempPath);
        }
      } catch (error) {
        // Best effort cleanup.
      }
      const message: string = '无法读取所选文件';
      this.showBanner('error', message);
      return ResultFactory.failure<LocalModInfo>('MOD_URI_READ_FAILED', message);
    }
    const modsDir: string = this.getSelectedModsDir();
    const result: CoreResult<LocalModInfo> =
      await this.localModManager.importModFile(tempPath, modsDir);
    try {
      if (FileSystemHelper.existsSync(tempPath)) {
        fs.unlinkSync(tempPath);
      }
    } catch (error) {
      // Cleanup best effort.
    }
    if (result.ok) {
      await this.refreshMods();
      await this.refreshInstances();
      this.showBanner('success', `已导入 Mod ${safeName}`);
    } else {
      this.showBanner('error', `导入 Mod 失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Modrinth
  // ---------------------------------------------------------------------------

  public async searchModrinth(keyword: string): Promise<CoreResult<RemoteModSummary[]>> {
    this.modrinthSearchLoading = true;
    const query: ModSearchQuery = {
      keyword: keyword.trim(),
      offset: 0,
      limit: 20,
      sortBy: 'downloads'
    };
    if (this.selectedInstance !== undefined) {
      query.gameVersion = this.selectedInstance.minecraftVersion;
      if (this.selectedInstance.modLoader !== ModLoaderType.VANILLA &&
        this.selectedInstance.modLoader !== ModLoaderType.UNKNOWN) {
        query.loader = this.selectedInstance.modLoader;
      }
    }
    const result: CoreResult<RemoteModSummary[]> =
      await this.modrinthRepository.searchMods(query);
    if (result.ok && result.data !== undefined) {
      this.modrinthResults = result.data;
      this.modrinthVersions = [];
      this.modrinthSelectedProjectId = '';
    } else {
      this.showBanner('error', `Modrinth 搜索失败: ${LauncherStore.errorText(result)}`);
    }
    this.modrinthSearchLoading = false;
    return result;
  }

  public async loadModrinthVersions(projectId: string): Promise<CoreResult<RemoteModVersion[]>> {
    this.modrinthSelectedProjectId = projectId;
    this.modrinthVersionsLoading = true;
    let gameVersion: string | undefined = undefined;
    let loader: ModLoaderType | undefined = undefined;
    if (this.selectedInstance !== undefined) {
      gameVersion = this.selectedInstance.minecraftVersion;
      if (this.selectedInstance.modLoader !== ModLoaderType.VANILLA &&
        this.selectedInstance.modLoader !== ModLoaderType.UNKNOWN) {
        loader = this.selectedInstance.modLoader;
      }
    }
    const result: CoreResult<RemoteModVersion[]> =
      await this.modrinthRepository.listModVersions(projectId, gameVersion, loader);
    if (result.ok && result.data !== undefined) {
      this.modrinthVersions = result.data;
    } else {
      this.showBanner('error', `获取 Modrinth 版本失败: ${LauncherStore.errorText(result)}`);
    }
    this.modrinthVersionsLoading = false;
    return result;
  }

  public collapseModrinthSelection(): void {
    this.modrinthSelectedProjectId = '';
    this.modrinthVersions = [];
  }

  public async downloadModrinthVersion(
    version: RemoteModVersion
  ): Promise<CoreResult<LocalModInfo>> {
    if (this.selectedInstance === undefined) {
      const message: string = '请先选择或安装一个游戏版本';
      this.showBanner('warning', message);
      return ResultFactory.failure<LocalModInfo>('NO_SELECTED_INSTANCE', message);
    }
    const modsDir: string = this.getSelectedModsDir();
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const result: CoreResult<LocalModInfo> =
      await this.modrinthRepository.downloadModVersion(version, modsDir, token, progress);
    if (result.ok && result.data !== undefined) {
      await this.refreshMods();
      await this.refreshInstances();
      this.showBanner('success', `已下载 Mod ${result.data.displayName}`);
    } else {
      this.showBanner('error', `下载 Modrinth Mod 失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Runtime / JDK / probe
  // ---------------------------------------------------------------------------

  public async refreshProbe(): Promise<void> {
    this.probeRefreshing = true;
    try {
      this.runtimeReport = await this.runtimeManager.probeDeviceEnvironment();
    } catch (error) {
      this.hmclLogger.warn('LauncherStore', `设备环境探针失败: ${LauncherStore.describeError(error as Object)}`);
    }
    this.probeRefreshing = false;
  }

  public async refreshRuntimes(): Promise<void> {
    try {
      this.javaRuntimes = await this.runtimeManager.listInstalledJavaRuntimes();
    } catch (error) {
      this.javaRuntimes = [];
    }
  }

  public async refreshJavaDownloadCatalog(): Promise<void> {
    if (this.javaRuntimeInstaller === undefined) {
      this.availableJavaDownloads = JavaRuntimeInstaller.buildFallbackOptions(
        this.settings.downloadSource === DownloadSourceType.BMCLAPI
      );
      return;
    }
    this.javaCatalogLoading = true;
    try {
      const preferMirror: boolean = this.settings.downloadSource === DownloadSourceType.BMCLAPI;
      this.availableJavaDownloads = await this.javaRuntimeInstaller.fetchAvailableRuntimes(preferMirror);
    } catch (error) {
      this.availableJavaDownloads = JavaRuntimeInstaller.buildFallbackOptions(
        this.settings.downloadSource === DownloadSourceType.BMCLAPI
      );
    }
    this.javaCatalogLoading = false;
  }

  public async installJavaRuntimeOption(
    option: JavaRuntimeDownloadOption
  ): Promise<CoreResult<JavaRuntimeInfo>> {
    if (this.javaRuntimeInstaller === undefined) {
      const msg: string = '运行环境安装器尚未初始化';
      this.showBanner('error', msg);
      return ResultFactory.failure<JavaRuntimeInfo>('INSTALLER_NOT_READY', msg);
    }
    if (this.installingJavaId.length > 0) {
      const msg: string = '已有 OpenJDK 正在下载配置中，请稍候';
      this.showBanner('warning', msg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_INSTALL_BUSY', msg);
    }
    this.installingJavaId = option.id;
    this.showBanner('info', `开始自动下载并配置 ${option.displayName} (${option.javaVersion})...`);
    const token: SimpleCancellationToken = new SimpleCancellationToken();
    const progress: (snapshot: ProgressSnapshot) => void = (snapshot: ProgressSnapshot): void => {
      this.downloadTokens.set(snapshot.taskId, token);
      this.onDownloadProgress(snapshot);
    };
    const result: CoreResult<JavaRuntimeInfo> = await this.javaRuntimeInstaller.installRuntime(
      option,
      this.buildDownloadOptions(),
      token,
      progress
    );
    this.installingJavaId = '';
    if (result.ok && result.data !== undefined) {
      await this.refreshRuntimes();
      this.showBanner('success', `已自动配置 ${result.data.name}，可直接在版本中使用`);
    } else {
      this.showBanner('error', `OpenJDK 自动配置失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  public async autoInstallJavaForMajor(
    requiredMajor: number
  ): Promise<CoreResult<JavaRuntimeInfo>> {
    if (this.javaRuntimeInstaller === undefined) {
      const msg: string = '运行环境安装器尚未初始化';
      this.showBanner('error', msg);
      return ResultFactory.failure<JavaRuntimeInfo>('INSTALLER_NOT_READY', msg);
    }
    const preferMirror: boolean = this.settings.downloadSource === DownloadSourceType.BMCLAPI;
    const option: JavaRuntimeDownloadOption | undefined =
      await this.javaRuntimeInstaller.findRecommendedOptionForMajor(requiredMajor, preferMirror);
    if (option === undefined) {
      const msg: string = `未找到适配 Java ${requiredMajor} 的 OHOS OpenJDK 安装包`;
      this.showBanner('error', msg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_OPTION_NOT_FOUND', msg);
    }
    const res: CoreResult<JavaRuntimeInfo> = await this.installJavaRuntimeOption(option);
    if (res.ok && this.launchPreviewVisible) {
      await this.runLaunchPreflight();
    }
    return res;
  }

  public async registerJavaRuntime(
    homeDir: string,
    displayName?: string
  ): Promise<CoreResult<JavaRuntimeInfo>> {
    const result: CoreResult<JavaRuntimeInfo> =
      await this.runtimeManager.registerJavaRuntimeDir(homeDir, displayName);
    if (result.ok && result.data !== undefined) {
      await this.refreshRuntimes();
      this.showBanner('success', `已注册 Java ${result.data.majorVersion}：${result.data.homeDir}`);
    } else {
      this.showBanner('error', `注册 JDK 失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  public async removeJavaRuntime(runtimeId: string): Promise<CoreResult<boolean>> {
    const result: CoreResult<boolean> = await this.runtimeManager.removeJavaRuntime(runtimeId);
    if (result.ok) {
      await this.refreshRuntimes();
      this.showBanner('success', result.data === true ? '已移除 JDK 目录' : 'JDK 不存在');
    } else {
      this.showBanner('error', `移除 JDK 失败: ${LauncherStore.errorText(result)}`);
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Launch preflight
  // ---------------------------------------------------------------------------

  private async resolveJavaHomeForInstance(instance: GameInstance): Promise<string> {
    let requiredMajor: number = 8;
    const mergedResult: CoreResult<MinecraftVersionJson> =
      await this.gameRepository.loadMergedVersionJson(instance.id);
    if (mergedResult.ok && mergedResult.data !== undefined &&
      mergedResult.data.javaVersion !== undefined &&
      mergedResult.data.javaVersion.majorVersion > 0) {
      requiredMajor = mergedResult.data.javaVersion.majorVersion;
    }
    let runtime: JavaRuntimeInfo | undefined = undefined;
    if (instance.settings.javaRuntimeId !== 'auto') {
      for (const candidate of this.javaRuntimes) {
        if (candidate.id === instance.settings.javaRuntimeId && candidate.verified) {
          runtime = candidate;
          break;
        }
      }
    }
    if (runtime === undefined) {
      runtime = await this.runtimeManager.selectBestJavaRuntime(requiredMajor);
    }
    return runtime !== undefined ? runtime.homeDir : '';
  }

  public async runLaunchPreflight(): Promise<CoreResult<LaunchExecutionReport>> {
    if (this.launchPreflightBusy) {
      return ResultFactory.failure<LaunchExecutionReport>(
        'LAUNCH_PREFLIGHT_BUSY',
        '启动预检正在进行中'
      );
    }
    if (this.selectedInstance === undefined) {
      const message: string = '请先安装并选择一个游戏版本';
      this.showBanner('warning', message);
      return ResultFactory.failure<LaunchExecutionReport>('NO_SELECTED_INSTANCE', message);
    }
    if (this.selectedAccount === undefined) {
      const message: string = '请先在账号管理中添加并选择一个账号';
      this.showBanner('warning', message);
      return ResultFactory.failure<LaunchExecutionReport>('NO_SELECTED_ACCOUNT', message);
    }
    this.launchPreflightBusy = true;
    this.lastLaunchSpec = undefined;
    this.lastLaunchResult = undefined;
    this.lastLaunchError = '';
    await this.refreshRuntimes();
    await this.refreshProbe();
    const instance: GameInstance = this.selectedInstance;
    const account: AccountProfile = this.selectedAccount;
    const javaHome: string = await this.resolveJavaHomeForInstance(instance);
    const specResult: CoreResult<LaunchSpec> =
      await this.launchOptionsBuilder.buildLaunchSpec(instance, account, javaHome);
    if (!specResult.ok || specResult.data === undefined) {
      this.lastLaunchError = `生成启动参数失败: ${LauncherStore.errorText(specResult)}`;
      this.launchPreviewVisible = true;
      this.launchPreflightBusy = false;
      this.showBanner('error', this.lastLaunchError);
      return ResultFactory.failure<LaunchExecutionReport>(
        specResult.error !== undefined ? specResult.error.code : 'LAUNCH_SPEC_BUILD_FAILED',
        this.lastLaunchError,
        specResult.error !== undefined ? specResult.error.detail : undefined
      );
    }
    let effectiveResolutionScale: number = this.settings.defaultResolutionScale;
    if (instance.settings.resolutionScale !== undefined) {
      effectiveResolutionScale = instance.settings.resolutionScale;
    }
    effectiveResolutionScale = Math.min(1.0, Math.max(0.35, effectiveResolutionScale));
    specResult.data.resolutionScale = effectiveResolutionScale;
    this.lastLaunchSpec = specResult.data;
    const executionResult: CoreResult<LaunchExecutionReport> =
      await this.runtimeManager.validateAndDryRunLaunch(specResult.data);
    if (executionResult.ok && executionResult.data !== undefined) {
      this.lastLaunchResult = executionResult.data;
      this.lastLaunchError = '';
      this.hmclLogger.info('LauncherStore', `启动预检完成: ${executionResult.data.code} ${executionResult.data.specValidationSummary}`);
    } else {
      this.lastLaunchResult = undefined;
      this.lastLaunchError = LauncherStore.errorText(executionResult);
      this.showBanner('error', `启动预检失败: ${this.lastLaunchError}`);
    }
    this.launchPreviewVisible = true;
    this.launchPreflightBusy = false;
    return executionResult;
  }

  public closeLaunchPreview(): void {
    this.launchPreviewVisible = false;
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  public isGameInstanceRunning(): boolean {
    return this.activeGameState === 'running' || this.activeGameState === 'starting';
  }

  public refreshNativeGameState(): void {
    try {
      const state: NativeGameState = NativeRuntimeClient.getGameState();
      this.activeGameState = state.state;
      this.activeGameVersionId = state.versionId;
    } catch (error) {
      this.activeGameState = 'idle';
      this.activeGameVersionId = '';
    }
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

/**
 * Copy plain text into the system pasteboard for shared copy buttons.
 */
export async function copyTextToClipboard(text: string): Promise<boolean> {
  try {
    const data: pasteboard.PasteData =
      pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
    await board.setData(data);
    return true;
  } catch (error) {
    return false;
  }
}

/**
 * Open an external URL (Microsoft device login, Authlib server docs...) with
 * the system browser.
 */
export async function openExternalUrl(
  context: common.UIAbilityContext,
  url: string
): Promise<boolean> {
  try {
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: url
    };
    await context.startAbility(want);
    return true;
  } catch (error) {
    return false;
  }
}

export const launcherStore: LauncherStore = new LauncherStore();

export function getLauncherStore(): LauncherStore {
  return launcherStore;
}
