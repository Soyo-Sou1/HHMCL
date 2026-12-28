import { LauncherStore, launcherStore } from '../state/LauncherStore';
import { IconTile } from './HmclUi';

/**
 * Unified empty-state guidance card used by every list view (UI 2.0).
 */
@ComponentV2
export struct EmptyStateView {
  @Param store: LauncherStore = launcherStore;
  @Param icon: Resource = $r('sys.symbol.archivebox');
  @Param title: string = '暂无内容';
  @Param description: string = '';
  @Param actionText: string = '';
  @Param compact: boolean = false;
  @Event onAction: () => void = () => {
  };

  build() {
    Column({ space: 10 }) {
      IconTile({
        icon: this.icon,
        iconColor: this.store.theme.primary,
        tileColor: this.store.theme.primarySoft,
        tileSize: this.compact ? 48 : 60,
        iconSize: this.compact ? 22 : 28,
        radius: this.compact ? 16 : 20
      })
      Text(this.title)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.store.theme.textPrimary)
        .textAlign(TextAlign.Center)
        .margin({ top: 4 })
      if (this.description.length > 0) {
        Text(this.description)
          .fontSize(13)
          .fontColor(this.store.theme.textSecondary)
          .textAlign(TextAlign.Center)
          .lineHeight(20)
          .constraintSize({ maxWidth: 420 })
      }
      if (this.actionText.length > 0) {
        Button(this.actionText)
          .height(40)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.store.theme.onPrimary)
          .backgroundColor(this.store.theme.primary)
          .borderRadius(20)
          .padding({ left: 22, right: 22 })
          .margin({ top: 4 })
          .onClick(() => {
            this.onAction();
          })
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: this.compact ? 20 : 28, bottom: this.compact ? 20 : 28 })
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.store.theme.cardBg)
    .borderRadius(20)
    .border({ width: 1, color: this.store.theme.borderColor })
  }
}
