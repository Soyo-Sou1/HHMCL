import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LaunchSpec } from 'hmcl_core';
import { NativeRuntimeClient } from 'native_runtime';
import { DownloadTaskOverlay } from '../components/DownloadTaskOverlay';
import { HmclNavigationShell } from '../components/HmclNavigationShell';
import { IconButton } from '../components/HmclUi';
import { LaunchPreviewDialog } from '../components/LaunchPreviewDialog';
import { AppChrome, appChrome } from '../state/AppChrome';
import { LauncherStore, launcherStore } from '../state/LauncherStore';
import { HMCL_WIDE_BREAKPOINT } from '../theme/HmclTheme';

/**
 * UI 2.0 entry page: edge-to-edge immersive HMCL launcher shell with
 * safe-area-aware banner, on-demand download sheet (never blocks bottom tabs),
 * and launch preflight dialog.
 */
@Entry
@ComponentV2
struct Index {
  @Local store: LauncherStore = launcherStore;
  @Local chrome: AppChrome = appChrome;
  @Local isWide: boolean = false;

  private gameStatePollTimer: number = -1;

  aboutToAppear(): void {
    let filesDir: string = '';
    try {
      const hostContext = this.getUIContext().getHostContext();
      const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
      if (context !== undefined && context.filesDir !== undefined) {
        filesDir = context.filesDir;
      }
    } catch (error) {
      filesDir = '';
    }
    if (filesDir.length === 0) {
      try {
        const stored: string | undefined = AppStorage.get<string>('hmclFilesDir');
        if (stored !== undefined) {
          filesDir = stored;
        }
      } catch (error) {
        filesDir = '';
      }
    }
    this.initLauncherAndAutoLaunch(filesDir);
  }

  private async initLauncherAndAutoLaunch(filesDir: string): Promise<void> {
    await this.store.initialize(filesDir);
    this.store.refreshNativeGameState();
    this.chrome.refreshInsets();
    this.chrome.applySystemBarTheme(this.store.theme.isDark);
    const pendingSpec: LaunchSpec | undefined = this.store.consumePendingAutoLaunch();
    if (pendingSpec !== undefined && !NativeRuntimeClient.needsProcessRestart()) {
      this.store.lastLaunchSpec = pendingSpec;
      try {
        this.getUIContext().getRouter().pushUrl({ url: 'pages/GamePage' }).catch((err: BusinessError) => {
          this.store.showBanner('error', `打开游戏页失败：${err.code} ${err.message}`);
        });
      } catch (error) {
        this.store.showBanner('error', `打开游戏页失败：${String(error)}`);
      }
    }
  }

  onPageShow(): void {
    this.store.refreshNativeGameState();
    this.startGameStateWatchIfNeeded();
  }

  onPageHide(): void {
    this.stopGameStateWatch();
  }

  aboutToDisappear(): void {
    this.stopGameStateWatch();
  }

  private startGameStateWatchIfNeeded(): void {
    this.stopGameStateWatch();
    if (!this.store.isGameInstanceRunning()) {
      return;
    }
    this.gameStatePollTimer = setInterval(() => {
      this.store.refreshNativeGameState();
      if (!this.store.isGameInstanceRunning()) {
        this.stopGameStateWatch();
      }
    }, 1000);
  }

  private stopGameStateWatch(): void {
    if (this.gameStatePollTimer !== -1) {
      clearInterval(this.gameStatePollTimer);
      this.gameStatePollTimer = -1;
    }
  }

  private bannerColor(level: string): string {
    if (level === 'success') {
      return this.store.theme.success;
    }
    if (level === 'warning') {
      return this.store.theme.warning;
    }
    if (level === 'error') {
      return this.store.theme.danger;
    }
    return this.store.theme.primary;
  }

  private bannerSoftBg(level: string): string {
    if (level === 'success') {
      return this.store.theme.successSoft;
    }
    if (level === 'warning') {
      return this.store.theme.warningSoft;
    }
    if (level === 'error') {
      return this.store.theme.dangerSoft;
    }
    return this.store.theme.primarySoft;
  }

  private bannerIcon(level: string): Resource {
    if (level === 'success') {
      return $r('sys.symbol.checkmark_circle_fill');
    }
    if (level === 'warning') {
      return $r('sys.symbol.exclamationmark_triangle_fill');
    }
    if (level === 'error') {
      return $r('sys.symbol.xmark_circle_fill');
    }
    return $r('sys.symbol.info_circle_fill');
  }

  private bannerLevelLabel(level: string): string {
    if (level === 'success') {
      return '操作成功';
    }
    if (level === 'warning') {
      return '注意事项';
    }
    if (level === 'error') {
      return '发生错误';
    }
    return '系统提示';
  }

  @Builder
  BannerOverlay() {
    Column() {
      if (this.store.banner !== undefined) {
        Row({ space: 10 }) {
          Stack() {
            SymbolGlyph(this.bannerIcon(this.store.banner.level))
              .fontSize(18)
              .fontColor([this.bannerColor(this.store.banner.level)])
          }
          .width(32)
          .height(32)
          .borderRadius(10)
          .backgroundColor(this.bannerSoftBg(this.store.banner.level))

          Column({ space: 2 }) {
            Text(this.bannerLevelLabel(this.store.banner.level))
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.bannerColor(this.store.banner.level))
            Text(this.store.banner.text)
              .fontSize(13)
              .fontColor(this.store.theme.textPrimary)
              .lineHeight(18)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          IconButton({
            store: this.store,
            icon: $r('sys.symbol.xmark'),
            boxSize: 30,
            iconSize: 14,
            onTap: () => {
              this.store.dismissBanner();
            }
          })
        }
        .width('92%')
        .constraintSize({ maxWidth: 620 })
        .padding({ left: 12, right: 10, top: 10, bottom: 10 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(16)
        .border({ width: 1, color: this.store.theme.borderColor })
        .shadow({ radius: 20, color: this.store.theme.shadow, offsetX: 0, offsetY: 6 })
      }
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.chrome.topInset + 10 })
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Transparent)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      HmclNavigationShell({
        store: this.store,
        chrome: this.chrome,
        isWide: this.isWide
      })

      if (this.chrome.downloadCenterVisible) {
        DownloadTaskOverlay({
          store: this.store,
          chrome: this.chrome,
          isWide: this.isWide
        })
      }

      if (this.store.launchPreviewVisible) {
        LaunchPreviewDialog({ store: this.store })
      }

      if (this.store.banner !== undefined) {
        this.BannerOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.store.theme.surfaceBg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      const widthValue: number = parseFloat(newArea.width.toString());
      if (widthValue > 0) {
        this.isWide = widthValue >= HMCL_WIDE_BREAKPOINT;
      }
    })
  }
}
