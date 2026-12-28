import { LauncherStore, launcherStore } from '../state/LauncherStore';

/**
 * HMCL-Harmony UI 2.0 shared building blocks.
 *
 * All icons are HarmonyOS native `SymbolGlyph($r('sys.symbol.xxx'))` vectors whose
 * names were verified against the API 26 SDK `sysResource.js` symbol table.
 */

/** Rounded square tile with a centered symbol icon. */
@ComponentV2
export struct IconTile {
  @Param icon: Resource = $r('sys.symbol.house');
  @Param iconColor: string = '#2F6FED';
  @Param tileColor: string = '#1A2F6FED';
  @Param tileSize: number = 36;
  @Param iconSize: number = 18;
  @Param radius: number = 12;

  build() {
    Stack() {
      SymbolGlyph(this.icon)
        .fontSize(this.iconSize)
        .fontColor([this.iconColor])
    }
    .width(this.tileSize)
    .height(this.tileSize)
    .borderRadius(this.radius)
    .backgroundColor(this.tileColor)
    .clip(true)
  }
}

/** Circular icon-only button (close, refresh, copy...). */
@ComponentV2
export struct IconButton {
  @Param store: LauncherStore = launcherStore;
  @Param icon: Resource = $r('sys.symbol.xmark');
  @Param tint: string = '';
  @Param bg: string = '';
  @Param boxSize: number = 36;
  @Param iconSize: number = 18;
  @Param enabledState: boolean = true;
  @Event onTap: () => void = () => {
  };

  build() {
    Stack() {
      SymbolGlyph(this.icon)
        .fontSize(this.iconSize)
        .fontColor([this.tint.length > 0 ? this.tint : this.store.theme.textPrimary])
    }
    .width(this.boxSize)
    .height(this.boxSize)
    .borderRadius(this.boxSize / 2)
    .backgroundColor(this.bg.length > 0 ? this.bg : this.store.theme.surfaceNested)
    .opacity(this.enabledState ? 1 : 0.45)
    .onClick(() => {
      if (this.enabledState) {
        this.onTap();
      }
    })
  }
}

/** Small translucent pill badge. */
@ComponentV2
export struct SoftBadge {
  @Param text: string = '';
  @Param textColor: string = '#2F6FED';
  @Param bgColor: string = '#1A2F6FED';
  @Param fontSizeValue: number = 11;

  build() {
    Text(this.text)
      .fontSize(this.fontSizeValue)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.textColor)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .borderRadius(9)
      .backgroundColor(this.bgColor)
  }
}

/**
 * Card heading: optional icon tile + title/subtitle (flex 1) + optional
 * trailing action button. The text column always uses layoutWeight(1) so the
 * trailing action is never pushed outside the card edge.
 */
@ComponentV2
export struct SectionHeader {
  @Param store: LauncherStore = launcherStore;
  @Param icon: Resource | undefined = undefined;
  @Param title: string = '';
  @Param subtitle: string = '';
  @Param tint: string = '';
  @Param actionText: string = '';
  @Param actionIcon: Resource | undefined = undefined;
  @Param actionPrimary: boolean = false;
  @Param actionEnabled: boolean = true;
  @Event onAction: () => void = () => {
  };

  private tintColor(): string {
    return this.tint.length > 0 ? this.tint : this.store.theme.primary;
  }

  build() {
    Row({ space: 12 }) {
      if (this.icon !== undefined) {
        IconTile({
          icon: this.icon,
          iconColor: this.tintColor(),
          tileColor: this.store.theme.primarySoft,
          tileSize: 36,
          iconSize: 18,
          radius: 12
        })
      }
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.theme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(17)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.actionText.length > 0 || this.actionIcon !== undefined) {
        Row({ space: 4 }) {
          if (this.actionIcon !== undefined) {
            SymbolGlyph(this.actionIcon)
              .fontSize(14)
              .fontColor([this.actionPrimary ? this.store.theme.onPrimary : this.store.theme.primary])
          }
          if (this.actionText.length > 0) {
            Text(this.actionText)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.actionPrimary ? this.store.theme.onPrimary : this.store.theme.primary)
              .maxLines(1)
          }
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .backgroundColor(this.actionPrimary ? this.store.theme.primary : this.store.theme.primarySoft)
        .opacity(this.actionEnabled ? 1 : 0.5)
        .flexShrink(0)
        .onClick(() => {
          if (this.actionEnabled) {
            this.onAction();
          }
        })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }
}

/** Segmented pill tabs (Segmented Pill Tabs). Items share the width evenly. */
@ComponentV2
export struct PillTabs {
  @Param store: LauncherStore = launcherStore;
  @Param labels: string[] = [];
  @Param selectedIndex: number = 0;
  @Event onSelect: (index: number) => void = (index: number) => {
  };

  build() {
    Row({ space: 2 }) {
      ForEach(this.labels, (label: string, index: number) => {
        Text(label)
          .fontSize(13)
          .fontWeight(this.selectedIndex === index ? FontWeight.Bold : FontWeight.Regular)
          .fontColor(this.selectedIndex === index ? this.store.theme.primary : this.store.theme.textSecondary)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .height(32)
          .padding({ left: 6, right: 6 })
          .layoutWeight(1)
          .borderRadius(16)
          .backgroundColor(this.selectedIndex === index
            ? (this.store.theme.isDark ? '#2C3442' : '#FFFFFF')
            : Color.Transparent)
          .shadow({
            radius: this.selectedIndex === index ? 6 : 0,
            color: this.store.theme.shadow,
            offsetX: 0,
            offsetY: this.selectedIndex === index ? 1 : 0
          })
          .onClick(() => {
            if (this.selectedIndex !== index) {
              this.onSelect(index);
            }
          })
      }, (label: string, index: number) => `${index}-${label}`)
    }
    .width('100%')
    .padding(3)
    .borderRadius(19)
    .backgroundColor(this.store.theme.surfaceNested)
  }
}

/** Compact key/value info row used inside cards (wraps long values). */
@ComponentV2
export struct InfoRow {
  @Param store: LauncherStore = launcherStore;
  @Param label: string = '';
  @Param value: string = '';
  @Param valueColor: string = '';
  @Param maxValueLines: number = 2;

  build() {
    Row({ space: 12 }) {
      Text(this.label)
        .fontSize(13)
        .fontColor(this.store.theme.textSecondary)
        .width(84)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.value)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.valueColor.length > 0 ? this.valueColor : this.store.theme.textPrimary)
        .layoutWeight(1)
        .textAlign(TextAlign.End)
        .maxLines(this.maxValueLines)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 6, bottom: 6 })
  }
}
