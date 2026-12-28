import { display, window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x3200;
const TAG: string = 'HMCLChrome';

export const STORAGE_KEY_TOP_SAFE_AREA: string = 'topSafeAreaVp';
export const STORAGE_KEY_BOTTOM_SAFE_AREA: string = 'bottomSafeAreaVp';

/**
 * Window chrome state for the immersive (edge-to-edge) UI 2.0 layout.
 *
 * - Owns the main window reference created in EntryAbility.
 * - Converts AvoidArea rects (px) into reactive vp insets so that top bars,
 *   side bars, bottom bars and overlays can pad themselves correctly.
 * - Syncs status / navigation bar content colors with the active theme.
 * - Hosts global UI chrome flags (download center sheet visibility).
 */
@ObservedV2
export class AppChrome {
  /** Status bar height (vp). */
  @Trace public topInset: number = 0;
  /** Bottom navigation indicator (gesture bar) height (vp). */
  @Trace public bottomInset: number = 0;
  /** Cutout / system bar width on the left edge in landscape (vp). */
  @Trace public leftInset: number = 0;
  /** Cutout / system bar width on the right edge in landscape (vp). */
  @Trace public rightInset: number = 0;
  @Trace public keyboardHeight: number = 0;
  /** Whether the download task manager bottom sheet is open. */
  @Trace public downloadCenterVisible: boolean = false;

  private mainWindow: window.Window | undefined = undefined;
  private darkSystemBars: boolean = false;
  private systemBarsApplied: boolean = false;

  private displayDensity(): number {
    try {
      const defaultDisplay: display.Display = display.getDefaultDisplaySync();
      if (defaultDisplay.densityPixels > 0) {
        return defaultDisplay.densityPixels;
      }
    } catch (error) {
    }
    return 1;
  }

  public attachWindow(win: window.Window, isDarkTheme: boolean): void {
    this.mainWindow = win;
    try {
      win.setWindowLayoutFullScreen(true).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setWindowLayoutFullScreen failed: %{public}d', err.code);
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setWindowLayoutFullScreen threw: %{public}s', String(error));
    }
    this.refreshInsets();
    try {
      win.on('avoidAreaChange', (data: window.AvoidAreaOptions) => {
        this.refreshInsets();
      });
      win.on('windowSizeChange', (size: window.Size) => {
        this.refreshInsets();
      });
      win.on('keyboardHeightChange', (heightPx: number) => {
        const density: number = this.displayDensity();
        this.keyboardHeight = Math.max(0, Math.round(heightPx / density));
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'register window listeners failed: %{public}s', String(error));
    }
    this.systemBarsApplied = false;
    this.applySystemBarTheme(isDarkTheme);
  }

  public detachWindow(): void {
    const win: window.Window | undefined = this.mainWindow;
    if (win !== undefined) {
      try {
        win.off('keyboardHeightChange');
        win.off('avoidAreaChange');
        win.off('windowSizeChange');
      } catch (error) {
        hilog.error(DOMAIN, TAG, 'unregister window listeners failed: %{public}s', String(error));
      }
    }
    this.mainWindow = undefined;
    this.keyboardHeight = 0;
  }

  /**
   * Re-read every relevant avoid area and publish vp insets.
   */
  public refreshInsets(): void {
    const win: window.Window | undefined = this.mainWindow;
    if (win === undefined) {
      return;
    }
    let density: number = 1;
    try {
      const defaultDisplay: display.Display = display.getDefaultDisplaySync();
      if (defaultDisplay.densityPixels > 0) {
        density = defaultDisplay.densityPixels;
      }
    } catch (error) {
      density = 1;
    }
    let topPx: number = 0;
    let bottomPx: number = 0;
    let leftPx: number = 0;
    let rightPx: number = 0;
    try {
      const systemArea: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      topPx = Math.max(topPx, systemArea.topRect.height);
      bottomPx = Math.max(bottomPx, systemArea.bottomRect.height);
      leftPx = Math.max(leftPx, systemArea.leftRect.width);
      rightPx = Math.max(rightPx, systemArea.rightRect.width);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'TYPE_SYSTEM avoid area unavailable');
    }
    try {
      const indicatorArea: window.AvoidArea =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      bottomPx = Math.max(bottomPx, indicatorArea.bottomRect.height);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'TYPE_NAVIGATION_INDICATOR avoid area unavailable');
    }
    try {
      const cutoutArea: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      leftPx = Math.max(leftPx, cutoutArea.leftRect.width);
      rightPx = Math.max(rightPx, cutoutArea.rightRect.width);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'TYPE_CUTOUT avoid area unavailable');
    }
    let keyboardPx: number = 0;
    let keyboardAreaAvailable: boolean = false;
    try {
      const keyboardArea: window.AvoidArea =
        win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
      keyboardPx = Math.max(0, keyboardArea.bottomRect.height);
      keyboardAreaAvailable = true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'TYPE_KEYBOARD avoid area unavailable');
    }
    const topVp: number = Math.round(topPx / density);
    const bottomVp: number = Math.round(bottomPx / density);
    const leftVp: number = Math.round(leftPx / density);
    const rightVp: number = Math.round(rightPx / density);
    if (topVp !== this.topInset) {
      this.topInset = topVp;
    }
    if (bottomVp !== this.bottomInset) {
      this.bottomInset = bottomVp;
    }
    if (leftVp !== this.leftInset) {
      this.leftInset = leftVp;
    }
    if (rightVp !== this.rightInset) {
      this.rightInset = rightVp;
    }
    if (keyboardAreaAvailable) {
      const keyboardVp: number = Math.max(0, Math.round(keyboardPx / density));
      if (keyboardVp !== this.keyboardHeight) {
        this.keyboardHeight = keyboardVp;
      }
    }
    AppStorage.setOrCreate<number>(STORAGE_KEY_TOP_SAFE_AREA, topVp);
    AppStorage.setOrCreate<number>(STORAGE_KEY_BOTTOM_SAFE_AREA, bottomVp);
  }

  /**
   * Transparent system bars + content color that matches the theme.
   */
  public applySystemBarTheme(isDarkTheme: boolean): void {
    const win: window.Window | undefined = this.mainWindow;
    if (win === undefined) {
      this.darkSystemBars = isDarkTheme;
      return;
    }
    if (this.systemBarsApplied && this.darkSystemBars === isDarkTheme) {
      return;
    }
    this.darkSystemBars = isDarkTheme;
    const contentColor: string = isDarkTheme ? '#FFFFFF' : '#1A202C';
    const properties: window.SystemBarProperties = {
      statusBarColor: '#00000000',
      navigationBarColor: '#00000000',
      statusBarContentColor: contentColor,
      navigationBarContentColor: contentColor
    };
    try {
      win.setWindowSystemBarProperties(properties).then(() => {
        this.systemBarsApplied = true;
      }).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setWindowSystemBarProperties failed: %{public}d', err.code);
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setWindowSystemBarProperties threw: %{public}s', String(error));
    }
  }

  /**
   * Enter landscape game mode: lock to landscape and hide both system bars.
   * Called by GamePage when it appears; window failures are logged but never
   * prevent the native game runtime from starting.
   */
  public enterGameMode(): void {
    const win: window.Window | undefined = this.mainWindow;
    if (win === undefined) {
      hilog.warn(DOMAIN, TAG, 'enterGameMode skipped: mainWindow unavailable');
      return;
    }
    try {
      win.setPreferredOrientation(window.Orientation.LANDSCAPE).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setPreferredOrientation(LANDSCAPE) failed: %{public}d', err.code);
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setPreferredOrientation(LANDSCAPE) threw: %{public}s', String(error));
    }
    try {
      win.setWindowBackgroundColor('#000000');
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setWindowBackgroundColor(#000000) threw: %{public}s', String(error));
    }
    try {
      win.setWindowSystemBarEnable([]).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setWindowSystemBarEnable([]) failed: %{public}d', err.code);
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setWindowSystemBarEnable([]) threw: %{public}s', String(error));
    }
    // Force exitGameMode() to re-apply bar properties after restoring the bars.
    this.systemBarsApplied = false;
  }

  /**
   * Leave game mode: restore the system orientation and both system bars,
   * then re-apply the status/navigation icon color for the active theme.
   */
  public exitGameMode(isDarkTheme: boolean): void {
    this.keyboardHeight = 0;
    const win: window.Window | undefined = this.mainWindow;
    if (win === undefined) {
      this.darkSystemBars = isDarkTheme;
      return;
    }
    try {
      win.setWindowBackgroundColor(isDarkTheme ? '#0B0F17' : '#F4F7FB');
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setWindowBackgroundColor(restore) threw: %{public}s', String(error));
    }
    try {
      win.setPreferredOrientation(window.Orientation.AUTO_ROTATION_UNSPECIFIED).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setPreferredOrientation(AUTO_ROTATION_UNSPECIFIED) failed: %{public}d', err.code);
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setPreferredOrientation(AUTO_ROTATION_UNSPECIFIED) threw: %{public}s', String(error));
    }
    try {
      win.setWindowSystemBarEnable(['status', 'navigation']).catch((err: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'setWindowSystemBarEnable(restore) failed: %{public}d', err.code);
      });
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'setWindowSystemBarEnable(restore) threw: %{public}s', String(error));
    }
    this.systemBarsApplied = false;
    this.applySystemBarTheme(isDarkTheme);
  }
}

export const appChrome: AppChrome = new AppChrome();
