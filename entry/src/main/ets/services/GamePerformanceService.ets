import { BusinessError } from '@kit.BasicServicesKit';
import { gamePerformance } from '@kit.GameServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const GAME_PERF_LOG_DOMAIN: number = 0x3200;
const GAME_PERF_LOG_TAG: string = 'HHMCLRuntime';
const MAX_RESOLUTION_TEXT: string = '2760x1256';

type DeviceInfoCallback = (info: gamePerformance.DeviceInfo) => void;

@ObservedV2
export class GamePerformanceService {
  @Trace public initialized: boolean = false;
  @Trace public performanceModeActive: boolean = false;
  @Trace public tempLevel: number = 0;
  @Trace public gpuLoadLevel: number = 0;
  @Trace public gpuFreqMHz: number = 0;
  @Trace public targetFps: number = 120;
  @Trace public lastStatusMessage: string = '待命';

  public lastInitErrorCode: number = 0;
  public lastInitErrorMessage: string = '';

  private initPromise: Promise<boolean> | undefined = undefined;
  private deviceStateSubscribed: boolean = false;
  private readonly deviceStateCallback: DeviceInfoCallback =
    (info: gamePerformance.DeviceInfo): void => {
      this.applyDeviceInfo(info);
    };

  public async ensureInitialized(): Promise<boolean> {
    if (this.initialized) {
      return true;
    }
    if (this.initPromise !== undefined) {
      return await this.initPromise;
    }
    this.initPromise = this.initializeInternal();
    try {
      return await this.initPromise;
    } finally {
      this.initPromise = undefined;
    }
  }

  private async initializeInternal(): Promise<boolean> {
    this.lastInitErrorCode = 0;
    this.lastInitErrorMessage = '';
    try {
      await gamePerformance.init({
        messageType: 0,
        bundleName: 'com.hmcl.harmony',
        appVersion: '1.0.0',
        engineType: 200,
        gameType: 3,
        vulkanSupported: true
      });
      this.initialized = true;
      this.lastStatusMessage = '已初始化';
      hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        '[HHMCL/GamePerf] init=OK');
      return true;
    } catch (error) {
      const businessError: BusinessError = error as BusinessError;
      const code: number = businessError.code !== undefined ? businessError.code : -1;
      const message: string = businessError.message !== undefined
        ? businessError.message : String(error);
      this.lastInitErrorCode = code;
      this.lastInitErrorMessage = message;
      this.lastStatusMessage = `初始化失败 code=${code} msg=${message}`;
      hilog.error(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] init=FAIL code=${code} msg=${message}`);
      return false;
    }
  }

  public async enterLoadingScene(width: number, height: number): Promise<void> {
    const ready: boolean = await this.ensureInitialized();
    if (!ready) {
      this.lastStatusMessage = '初始化失败，加载场景未上报';
      return;
    }
    this.performanceModeActive = false;
    const reported: boolean = await this.reportLoadingScene(width, height);
    this.subscribeDeviceState();
    await this.fetchInitialDeviceInfo();
    if (reported) {
      this.lastStatusMessage = '加载场景已上报';
    }
  }

  public async enterGamingScene(width: number, height: number): Promise<void> {
    const ready: boolean = await this.ensureInitialized();
    if (!ready) {
      this.performanceModeActive = false;
      this.lastStatusMessage = '初始化失败，游戏场景未上报';
      return;
    }
    this.subscribeDeviceState();
    const reported: boolean = await this.reportGamingScene(width, height);
    this.performanceModeActive = reported;
    if (reported) {
      this.lastStatusMessage = '游戏场景调度已激活';
    }
  }

  public async setTargetFps(fps: number, width: number, height: number): Promise<void> {
    const normalized: number = fps <= 75 ? 60 : (fps <= 105 ? 90 : 120);
    this.targetFps = normalized;
    if (this.performanceModeActive) {
      await this.reportGamingScene(width, height);
    } else {
      this.lastStatusMessage = `目标帧率 ${normalized} FPS`;
    }
  }

  public async exitGamingScene(): Promise<void> {
    if (this.deviceStateSubscribed) {
      try {
        gamePerformance.off('deviceStateChanged', this.deviceStateCallback);
        this.deviceStateSubscribed = false;
        hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
          '[HHMCL/GamePerf] deviceStateChanged unsubscribed');
      } catch (error) {
        this.deviceStateSubscribed = false;
        hilog.warn(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
          `[HHMCL/GamePerf] deviceStateChanged unsubscribe FAIL ${GamePerformanceService.errorDetail(error as Object)}`);
      }
    }
    if (this.initialized) {
      try {
        const homeScene: gamePerformance.GameSceneInfo = {
          messageType: 2,
          sceneID: 4,
          description: 'launcher-home',
          importanceLevel: 1,
          recommendedCpuLevel: 1,
          recommendedGpuLevel: 1,
          recommendedDdrLevel: 1,
          recommendedFps: 60
        };
        await gamePerformance.updateGameInfo<gamePerformance.GameSceneInfo>(homeScene);
        hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
          '[HHMCL/GamePerf] launcher-home scene OK');
      } catch (error) {
        hilog.warn(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
          `[HHMCL/GamePerf] launcher-home scene FAIL ${GamePerformanceService.errorDetail(error as Object)}`);
      }
    }
    this.performanceModeActive = false;
    this.lastStatusMessage = '游戏场景已退出';
  }

  private async reportLoadingScene(width: number, height: number): Promise<boolean> {
    try {
      await gamePerformance.updateGameInfo<gamePerformance.GameConfigInfo>(
        this.buildConfigInfo(width, height));
      const loadingScene: gamePerformance.GameSceneInfo = {
        messageType: 2,
        sceneID: 5,
        description: 'minecraft-loading',
        importanceLevel: 4,
        recommendedCpuLevel: 3,
        recommendedGpuLevel: 2,
        recommendedDdrLevel: 3,
        recommendedFps: this.targetFps,
        maxFps: 120
      };
      await gamePerformance.updateGameInfo<gamePerformance.GameSceneInfo>(loadingScene);
      hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] loading scene OK res=${this.resolutionText(width, height)} fps=${this.targetFps}`);
      return true;
    } catch (error) {
      const detail: string = GamePerformanceService.errorDetail(error as Object);
      this.lastStatusMessage = `加载场景上报失败: ${detail}`;
      hilog.error(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] loading scene FAIL ${detail}`);
      return false;
    }
  }

  private async reportGamingScene(width: number, height: number): Promise<boolean> {
    try {
      await gamePerformance.updateGameInfo<gamePerformance.GameConfigInfo>(
        this.buildConfigInfo(width, height));
      const gamingScene: gamePerformance.GameSceneInfo = {
        messageType: 2,
        sceneID: 7,
        description: 'minecraft-gaming',
        importanceLevel: 5,
        recommendedCpuLevel: 3,
        recommendedGpuLevel: 3,
        recommendedDdrLevel: 3,
        recommendedFps: this.targetFps,
        maxFps: 120,
        keyThread: 'render|Render thread'
      };
      await gamePerformance.updateGameInfo<gamePerformance.GameSceneInfo>(gamingScene);
      hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] gaming scene OK res=${this.resolutionText(width, height)} fps=${this.targetFps}`);
      return true;
    } catch (error) {
      const detail: string = GamePerformanceService.errorDetail(error as Object);
      this.lastStatusMessage = `游戏场景上报失败: ${detail}`;
      hilog.error(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] gaming scene FAIL ${detail}`);
      return false;
    }
  }

  private buildConfigInfo(width: number, height: number): gamePerformance.GameConfigInfo {
    return {
      messageType: 1,
      maxPictureQualityLevel: 4,
      currentPictureQualityLevel: 3,
      maxFrameRate: 120,
      currentFrameRate: this.targetFps,
      maxResolution: MAX_RESOLUTION_TEXT,
      currentResolution: this.resolutionText(width, height),
      antiAliasing: false,
      shadow: true,
      multithreading: true,
      particle: true,
      hdMode: true
    };
  }

  private resolutionText(width: number, height: number): string {
    if (width > 0 && height > 0) {
      return `${Math.round(width)}x${Math.round(height)}`;
    }
    return MAX_RESOLUTION_TEXT;
  }

  private subscribeDeviceState(): void {
    if (this.deviceStateSubscribed) {
      return;
    }
    try {
      gamePerformance.on('deviceStateChanged', this.deviceStateCallback);
      this.deviceStateSubscribed = true;
      hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        '[HHMCL/GamePerf] deviceStateChanged subscribed');
    } catch (error) {
      hilog.warn(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] deviceStateChanged subscribe FAIL ${GamePerformanceService.errorDetail(error as Object)}`);
    }
  }

  private async fetchInitialDeviceInfo(): Promise<void> {
    try {
      const scope: gamePerformance.DeviceInfoParameter[] = [
        { deviceInfoType: gamePerformance.DeviceInfoType.THERMAL },
        { deviceInfoType: gamePerformance.DeviceInfoType.GPU }
      ];
      const info: gamePerformance.DeviceInfo =
        await gamePerformance.getDeviceInfoByScope(scope);
      this.applyDeviceInfo(info);
      hilog.info(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] initial device info tempLevel=${this.tempLevel} gpuLoadLevel=${this.gpuLoadLevel} gpuFreqMHz=${this.gpuFreqMHz}`);
    } catch (error) {
      hilog.warn(GAME_PERF_LOG_DOMAIN, GAME_PERF_LOG_TAG, '%{public}s',
        `[HHMCL/GamePerf] initial device info FAIL ${GamePerformanceService.errorDetail(error as Object)}`);
    }
  }

  private applyDeviceInfo(info: gamePerformance.DeviceInfo): void {
    if (info === undefined || info === null) {
      return;
    }
    const temp: number = info.tempLevel;
    this.tempLevel = temp > 0 ? temp : 0;
    const gpu: gamePerformance.GpuInfo | undefined = info.gpuInfo;
    if (gpu !== undefined) {
      if (gpu.gpuLoadLevel !== undefined) {
        const load: number = gpu.gpuLoadLevel;
        this.gpuLoadLevel = load > 0 ? load : 0;
      }
      if (gpu.currentFrequency !== undefined) {
        const currentKHz: number = gpu.currentFrequency;
        this.gpuFreqMHz = currentKHz > 0 ? Math.round(currentKHz / 1000) : 0;
      }
    }
  }

  private static errorDetail(error: Object): string {
    const businessError: BusinessError = error as BusinessError;
    const code: number = businessError.code !== undefined ? businessError.code : -1;
    const message: string = businessError.message !== undefined
      ? businessError.message : String(error);
    return `code=${code} msg=${message}`;
  }
}

export const gamePerformanceService: GamePerformanceService = new GamePerformanceService();
