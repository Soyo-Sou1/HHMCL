import { uiMaterial } from '@kit.ArkUI';
import { AppChrome, appChrome } from '../state/AppChrome';
import {
  countActiveDownloads,
  countFinishedDownloads,
  downloadStageLabel,
  formatBytes,
  formatSpeed,
  overallDownloadPercent,
  totalDownloadSpeed
} from '../state/DownloadStats';
import { DownloadTaskState, LauncherStore, launcherStore } from '../state/LauncherStore';
import { HMCL_RADIUS_CARD } from '../theme/HmclTheme';
import { EmptyStateView } from './EmptyStateView';
import { IconButton, SoftBadge } from './HmclUi';

/**
 * UI 2.0 on-demand Download Task Manager Sheet.
 * Only mounted when `chrome.downloadCenterVisible === true`, triggered from the
 * top bar / sidebar download pill. Never blocks the bottom navigation bar when closed.
 */
@ComponentV2
export struct DownloadTaskOverlay {
  @Param store: LauncherStore = launcherStore;
  @Param chrome: AppChrome = appChrome;
  @Param isWide: boolean = false;

  private closeSheet(): void {
    this.chrome.downloadCenterVisible = false;
  }

  private buildSheetMaterial(): uiMaterial.Material {
    if (uiMaterial.isImmersiveMaterialSupported()) {
      const options: uiMaterial.ImmersiveOptions = {
        style: uiMaterial.ImmersiveStyle.THICK,
        interactive: true,
        applyShadow: true,
        lightEffect: { color: this.store.theme.primary }
      };
      return new uiMaterial.ImmersiveMaterial(options);
    }
    return uiMaterial.Material.empty;
  }

  @Builder
  ProgressBar(percent: number, failed: boolean, finished: boolean) {
    Stack({ alignContent: Alignment.Start }) {
      Row()
        .width('100%')
        .height(6)
        .backgroundColor(this.store.theme.borderColor)
        .borderRadius(3)
      Row()
        .width(`${Math.min(100, Math.max(0, percent))}%`)
        .height(6)
        .backgroundColor(
          failed ? this.store.theme.danger
            : (finished || percent >= 100 ? this.store.theme.success : this.store.theme.primary)
        )
        .borderRadius(3)
    }
    .width('100%')
    .height(6)
    .clip(true)
  }

  @Builder
  TaskCard(task: DownloadTaskState) {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(task.title.length > 0 ? task.title : task.taskId)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.store.theme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        SoftBadge({
          text: `${Math.floor(task.percent)}%`,
          textColor: task.failed
            ? this.store.theme.danger
            : (task.finished ? this.store.theme.success : this.store.theme.primary),
          bgColor: task.failed
            ? this.store.theme.dangerSoft
            : (task.finished ? this.store.theme.successSoft : this.store.theme.primarySoft)
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      this.ProgressBar(task.percent, task.failed, task.finished)

      Row({ space: 8 }) {
        Text(downloadStageLabel(task))
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(
            task.failed ? this.store.theme.danger
              : (task.finished ? this.store.theme.success : this.store.theme.primary)
          )

        Text(task.totalBytes > 0
          ? `${formatBytes(task.completedBytes)} / ${formatBytes(task.totalBytes)}`
          : formatBytes(task.completedBytes))
          .fontSize(11)
          .fontColor(this.store.theme.textSecondary)

        if (!task.finished) {
          Text(formatSpeed(task.speedBytesPerSec))
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
        }

        Blank()

        if (task.totalItems > 0) {
          Text(`${task.completedItems}/${task.totalItems}`)
            .fontSize(11)
            .fontColor(this.store.theme.textTertiary)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (task.errorMessage !== undefined && task.errorMessage.length > 0) {
        Text(task.errorMessage)
          .fontSize(11)
          .fontColor(this.store.theme.danger)
          .lineHeight(16)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }

      if (task.cancellable || task.finished) {
        Row({ space: 8 }) {
          Blank()
          if (task.cancellable) {
            Button('取消任务')
              .height(28)
              .fontSize(12)
              .fontColor(this.store.theme.danger)
              .backgroundColor(this.store.theme.dangerSoft)
              .borderRadius(14)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.store.cancelDownload(task.taskId);
              })
          }
          if (task.finished) {
            Button('移除记录')
              .height(28)
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.cardBg)
              .borderRadius(14)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.store.dismissDownload(task.taskId);
              })
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(this.store.theme.surfaceNested)
    .borderRadius(14)
    .border({ width: 1, color: this.store.theme.borderColor })
  }

  build() {
    Stack({ alignContent: this.isWide ? Alignment.Center : Alignment.Bottom }) {
      // Full-screen translucent scrim (tap outside to dismiss).
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.store.theme.scrim)
        .onClick(() => {
          this.closeSheet();
        })

      // Sheet container.
      Column({ space: 12 }) {
        if (!this.isWide) {
          Row()
            .width(38)
            .height(4)
            .borderRadius(2)
            .backgroundColor(this.store.theme.borderColor)
            .margin({ top: 2 })
        }

        // Sheet header.
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text('下载任务管理')
              .fontSize(17)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(countActiveDownloads(this.store.activeDownloads) > 0
              ? `${countActiveDownloads(this.store.activeDownloads)} 个进行中 · 总进度 ${overallDownloadPercent(this.store.activeDownloads)}% · ${formatSpeed(totalDownloadSpeed(this.store.activeDownloads))}`
              : (this.store.activeDownloads.length > 0
                ? `共 ${this.store.activeDownloads.length} 条记录，全部已结束`
                : '当前没有正在运行的下载任务'))
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          if (countFinishedDownloads(this.store.activeDownloads) > 0) {
            Button('清理完成')
              .height(30)
              .fontSize(12)
              .fontColor(this.store.theme.primary)
              .backgroundColor(this.store.theme.primarySoft)
              .borderRadius(15)
              .padding({ left: 12, right: 12 })
              .onClick(() => {
                this.store.clearFinishedDownloads();
              })
          }

          IconButton({
            store: this.store,
            icon: $r('sys.symbol.xmark'),
            boxSize: 32,
            iconSize: 15,
            onTap: () => {
              this.closeSheet();
            }
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.store.activeDownloads.length === 0) {
          EmptyStateView({
            store: this.store,
            icon: $r('sys.symbol.arrow_down_circle'),
            title: '下载队列为空',
            description: '在「下载」页面安装 Minecraft 本体、Fabric 加载器或 Modrinth Mod 时，实时进度会显示在这里。',
            compact: true
          })
        } else {
          Scroll() {
            Column({ space: 10 }) {
              ForEach(this.store.activeDownloads, (task: DownloadTaskState) => {
                this.TaskCard(task)
              }, (task: DownloadTaskState) => `${task.taskId}-${Math.floor(task.percent)}-${task.stage}-${task.finished}`)
            }
            .width('100%')
          }
          .width('100%')
          .constraintSize({ maxHeight: this.isWide ? 420 : 380 })
          .scrollBar(BarState.Off)
        }
      }
      .width(this.isWide ? '72%' : '100%')
      .constraintSize({ maxWidth: 560 })
      .padding({
        left: 16,
        right: 16,
        top: 12,
        bottom: this.isWide ? 18 : this.chrome.bottomInset + 16
      })
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(this.isWide
        ? HMCL_RADIUS_CARD
        : { topLeft: 26, topRight: 26, bottomLeft: 0, bottomRight: 0 })
      .border({ width: 1, color: this.store.theme.borderColor })
      .shadow({ radius: 28, color: this.store.theme.shadow, offsetX: 0, offsetY: -6 })
      .systemMaterial(this.buildSheetMaterial())
    }
    .width('100%')
    .height('100%')
  }
}
