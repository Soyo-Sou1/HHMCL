import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { appChrome } from '../state/AppChrome';
import { launcherStore } from '../state/LauncherStore';

const DOMAIN: number = 0x3200;
const TAG: string = 'HMCLAbility';

export default class EntryAbility extends UIAbility {
  public onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onCreate: %{public}s', JSON.stringify(want));
    AppStorage.setOrCreate<string>('hmclFilesDir', this.context.filesDir);
    AppStorage.setOrCreate<string>('hmclCacheDir', this.context.cacheDir);
    hilog.info(DOMAIN, TAG, 'Launch reason: %{public}d', launchParam.launchReason);
  }

  public onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, 'EntryAbility onWindowStageCreate');
    windowStage.getMainWindow().then((mainWindow: window.Window) => {
      appChrome.attachWindow(mainWindow, launcherStore.theme.isDark);
    }).catch((err: BusinessError) => {
      hilog.error(DOMAIN, TAG, 'getMainWindow failed: %{public}d %{public}s', err.code, err.message);
    });

    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load content: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'Succeeded in loading pages/Index');
      windowStage.getMainWindow().then((mainWindow: window.Window) => {
        appChrome.refreshInsets();
        appChrome.applySystemBarTheme(launcherStore.theme.isDark);
      }).catch((innerErr: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'post-load getMainWindow warning: %{public}d', innerErr.code);
      });
    });
  }

  public onWindowStageDestroy(): void {
    appChrome.detachWindow();
  }
}
