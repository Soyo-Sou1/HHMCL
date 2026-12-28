import {
  HdsTabs,
  HdsTabsController,
  HdsTabsFloatingStyle,
  hdsMaterial,
  SystemMaterialParams
} from '@kit.UIDesignKit';
import { AccountAvatarCard } from './AccountAvatarCard';
import { AppChrome, appChrome } from '../state/AppChrome';
import {
  countActiveDownloads,
  countFailedDownloads,
  formatSpeed,
  overallDownloadPercent,
  totalDownloadSpeed
} from '../state/DownloadStats';
import { LauncherStore, LauncherTab, launcherStore } from '../state/LauncherStore';
import { HomeView } from '../pages/views/HomeView';
import { VersionsView } from '../pages/views/VersionsView';
import { DownloadView } from '../pages/views/DownloadView';
import { ModsView } from '../pages/views/ModsView';
import { AccountsView } from '../pages/views/AccountsView';
import { SettingsView } from '../pages/views/SettingsView';

const MAIN_TABS: LauncherTab[] = [
  LauncherTab.HOME,
  LauncherTab.VERSIONS,
  LauncherTab.DOWNLOADS,
  LauncherTab.MODS,
  LauncherTab.SETTINGS
];

/**
 * UI 2.1 responsive HHMCL navigation shell with HarmonyOS 7 Immersive Light Effect:
 * - Narrow / portrait: official HdsTabs floating glass pill bottom bar (`barFloatingStyle` +
 *   `hdsMaterial.MaterialType.IMMERSIVE`) with barOverlap translucency, matching native HarmonyOS 7 apps.
 * - Wide / landscape (>= 600vp): classic HMCL left sidebar + account card + download badge.
 */
@ComponentV2
export struct HmclNavigationShell {
  @Param store: LauncherStore = launcherStore;
  @Param chrome: AppChrome = appChrome;
  @Param isWide: boolean = false;

  @Local currentTabIndex: number = 0;
  private readonly tabsController: HdsTabsController = new HdsTabsController();

  @Monitor('store.activeTab')
  onActiveTabChanged(): void {
    const idx: number = this.tabToIndex(this.store.activeTab);
    if (idx >= 0 && idx !== this.currentTabIndex) {
      this.currentTabIndex = idx;
      try {
        this.tabsController.changeIndex(idx);
      } catch (error) {
        // Ignore if HdsTabs is not currently mounted (e.g. wide mode).
      }
    }
  }

  aboutToAppear(): void {
    const idx: number = this.tabToIndex(this.store.activeTab);
    if (idx >= 0) {
      this.currentTabIndex = idx;
    }
  }

  private tabToIndex(tab: LauncherTab): number {
    for (let i: number = 0; i < MAIN_TABS.length; i++) {
      if (MAIN_TABS[i] === tab) {
        return i;
      }
    }
    return -1;
  }

  private indexToTab(index: number): LauncherTab {
    if (index >= 0 && index < MAIN_TABS.length) {
      return MAIN_TABS[index];
    }
    return LauncherTab.HOME;
  }

  private tabLabel(tab: LauncherTab): string {
    if (tab === LauncherTab.VERSIONS) {
      return '版本';
    }
    if (tab === LauncherTab.DOWNLOADS) {
      return '下载';
    }
    if (tab === LauncherTab.MODS) {
      return 'Mod';
    }
    if (tab === LauncherTab.SETTINGS) {
      return '设置';
    }
    if (tab === LauncherTab.ACCOUNTS) {
      return '账号';
    }
    return '主页';
  }

  private sideTabLabel(tab: LauncherTab): string {
    if (tab === LauncherTab.VERSIONS) {
      return '游戏版本';
    }
    if (tab === LauncherTab.DOWNLOADS) {
      return '下载中心';
    }
    if (tab === LauncherTab.MODS) {
      return 'Mod 管理';
    }
    if (tab === LauncherTab.SETTINGS) {
      return '启动器设置';
    }
    if (tab === LauncherTab.ACCOUNTS) {
      return '账号管理';
    }
    return '主页';
  }

  private tabSymbol(tab: LauncherTab, active: boolean): Resource {
    if (tab === LauncherTab.VERSIONS) {
      return $r('sys.symbol.square_grid_2x2');
    }
    if (tab === LauncherTab.DOWNLOADS) {
      return $r('sys.symbol.arrow_down_circle');
    }
    if (tab === LauncherTab.MODS) {
      return active ? $r('sys.symbol.archivebox_fill') : $r('sys.symbol.archivebox');
    }
    if (tab === LauncherTab.SETTINGS) {
      return active ? $r('sys.symbol.gearshape_fill') : $r('sys.symbol.gearshape');
    }
    if (tab === LauncherTab.ACCOUNTS) {
      return active ? $r('sys.symbol.person_fill') : $r('sys.symbol.person');
    }
    return active ? $r('sys.symbol.house_fill') : $r('sys.symbol.house');
  }

  private isActive(tab: LauncherTab): boolean {
    return this.store.activeTab === tab;
  }

  private openTab(tab: LauncherTab): void {
    if (tab === LauncherTab.ACCOUNTS) {
      this.store.openAccounts();
    } else {
      this.store.navigate(tab);
    }
  }

  private buildFloatingBarStyle(): HdsTabsFloatingStyle {
    const materialEffect: SystemMaterialParams = {
      materialType: hdsMaterial.MaterialType.IMMERSIVE,
      materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
    };
    const style: HdsTabsFloatingStyle = {
      barSideMargin: 16,
      barBottomMargin: Math.max(10, this.chrome.bottomInset),
      lightColor: this.store.theme.primary,
      systemMaterialEffect: materialEffect
    };
    return style;
  }

  @Builder
  WidePageContent() {
    Stack() {
      if (this.store.activeTab === LauncherTab.VERSIONS) {
        VersionsView({ store: this.store })
      } else if (this.store.activeTab === LauncherTab.DOWNLOADS) {
        DownloadView({ store: this.store })
      } else if (this.store.activeTab === LauncherTab.MODS) {
        ModsView({ store: this.store })
      } else if (this.store.activeTab === LauncherTab.ACCOUNTS) {
        AccountsView({ store: this.store })
      } else if (this.store.activeTab === LauncherTab.SETTINGS) {
        SettingsView({ store: this.store })
      } else {
        HomeView({ store: this.store })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  TopDownloadBadge() {
    Row({ space: 5 }) {
      SymbolGlyph($r('sys.symbol.arrow_down_circle'))
        .fontSize(16)
        .fontColor([
          countActiveDownloads(this.store.activeDownloads) > 0
            ? this.store.theme.onPrimary
            : (countFailedDownloads(this.store.activeDownloads) > 0
              ? this.store.theme.danger
              : this.store.theme.textPrimary)
        ])

      if (countActiveDownloads(this.store.activeDownloads) > 0) {
        Text(`${overallDownloadPercent(this.store.activeDownloads)}%`)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.theme.onPrimary)
          .maxLines(1)
      } else if (this.store.activeDownloads.length > 0) {
        Text(`${this.store.activeDownloads.length}`)
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor(countFailedDownloads(this.store.activeDownloads) > 0
            ? this.store.theme.danger
            : this.store.theme.primary)
          .maxLines(1)
      }
    }
    .height(34)
    .padding({
      left: 10,
      right: (this.store.activeDownloads.length > 0 ? 11 : 10)
    })
    .backgroundColor(
      countActiveDownloads(this.store.activeDownloads) > 0
        ? this.store.theme.primary
        : (countFailedDownloads(this.store.activeDownloads) > 0
          ? this.store.theme.dangerSoft
          : this.store.theme.surfaceNested)
    )
    .borderRadius(17)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chrome.downloadCenterVisible = true;
    })
  }

  @Builder
  SidebarDownloadButton() {
    Row({ space: 10 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.arrow_down_circle'))
          .fontSize(18)
          .fontColor([
            countActiveDownloads(this.store.activeDownloads) > 0
              ? this.store.theme.onPrimary
              : this.store.theme.primary
          ])
      }
      .width(34)
      .height(34)
      .borderRadius(11)
      .backgroundColor(
        countActiveDownloads(this.store.activeDownloads) > 0
          ? this.store.theme.primary
          : this.store.theme.primarySoft
      )

      Column({ space: 2 }) {
        Text(countActiveDownloads(this.store.activeDownloads) > 0
          ? `下载中 ${overallDownloadPercent(this.store.activeDownloads)}%`
          : (this.store.activeDownloads.length > 0
            ? `任务记录 (${this.store.activeDownloads.length})`
            : '下载队列空闲'))
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.store.theme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(countActiveDownloads(this.store.activeDownloads) > 0
          ? `${countActiveDownloads(this.store.activeDownloads)} 个进行中 · ${formatSpeed(totalDownloadSpeed(this.store.activeDownloads))}`
          : '点击管理下载任务')
          .fontSize(10)
          .fontColor(this.store.theme.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(13)
        .fontColor([this.store.theme.textTertiary])
    }
    .width('100%')
    .padding(10)
    .backgroundColor(this.store.theme.cardBg)
    .borderRadius(14)
    .border({ width: 1, color: this.store.theme.borderColor })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.chrome.downloadCenterVisible = true;
    })
  }

  @Builder
  SideNavItem(tab: LauncherTab) {
    Row({ space: 10 }) {
      SymbolGlyph(this.tabSymbol(tab, this.isActive(tab)))
        .fontSize(18)
        .fontColor([this.isActive(tab) ? this.store.theme.onPrimary : this.store.theme.textSecondary])
      Text(this.sideTabLabel(tab))
        .fontSize(14)
        .fontWeight(this.isActive(tab) ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(this.isActive(tab) ? this.store.theme.onPrimary : this.store.theme.textPrimary)
        .layoutWeight(1)
        .maxLines(1)
    }
    .width('100%')
    .height(44)
    .padding({ left: 13, right: 12 })
    .backgroundColor(this.isActive(tab) ? this.store.theme.primary : Color.Transparent)
    .borderRadius(13)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.openTab(tab);
    })
  }

  @Builder
  FloatingTabItem(tab: LauncherTab, index: number) {
    Column({ space: 2 }) {
      SymbolGlyph(this.tabSymbol(tab, this.currentTabIndex === index))
        .fontSize(22)
        .fontColor([
          this.currentTabIndex === index
            ? this.store.theme.primary
            : this.store.theme.textSecondary
        ])
      Text(this.tabLabel(tab))
        .fontSize(10)
        .fontWeight(this.currentTabIndex === index ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(
          this.currentTabIndex === index
            ? this.store.theme.primary
            : this.store.theme.textSecondary
        )
        .maxLines(1)
    }
    .width('100%')
    .height(54)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  WideLayout() {
    Row() {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Image($r('app.media.startIcon'))
            .width(30)
            .height(30)
            .borderRadius(8)
            .objectFit(ImageFit.Cover)

          Column({ space: 1 }) {
            Text('Hello!Harmony MCL')
              .fontSize(15)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('v1.0.0')
              .fontSize(10)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 4, top: 4, bottom: 2 })
        .alignItems(VerticalAlign.Center)

        AccountAvatarCard({
          store: this.store,
          compact: true,
          onSwitch: () => {
            this.store.openAccounts();
          }
        })

        Column({ space: 4 }) {
          this.SideNavItem(LauncherTab.HOME)
          this.SideNavItem(LauncherTab.VERSIONS)
          this.SideNavItem(LauncherTab.DOWNLOADS)
          this.SideNavItem(LauncherTab.MODS)
          this.SideNavItem(LauncherTab.ACCOUNTS)
          this.SideNavItem(LauncherTab.SETTINGS)
        }
        .width('100%')
        .margin({ top: 4 })

        Blank()

        this.SidebarDownloadButton()
      }
      .width(236 + this.chrome.leftInset)
      .height('100%')
      .padding({
        left: 14 + this.chrome.leftInset,
        right: 14,
        top: this.chrome.topInset + 12,
        bottom: this.chrome.bottomInset + 12
      })
      .backgroundColor(this.store.theme.sidebarBg)
      .border({ width: { right: 1 }, color: this.store.theme.borderColor })

      Column() {
        this.WidePageContent()
      }
      .layoutWeight(1)
      .height('100%')
      .padding({
        top: this.chrome.topInset,
        bottom: this.chrome.bottomInset,
        right: this.chrome.rightInset
      })
      .backgroundColor(this.store.theme.surfaceBg)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  NarrowTopBar() {
    Row({ space: 8 }) {
      if (this.store.activeTab === LauncherTab.ACCOUNTS) {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(14)
            .fontColor([this.store.theme.primary])
            .rotate({ angle: 180 })
          Text('返回')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.primary)
        }
        .height(34)
        .padding({ left: 10, right: 12 })
        .backgroundColor(this.store.theme.primarySoft)
        .borderRadius(17)
        .onClick(() => {
          this.store.closeAccounts();
        })

        Text('Hello!Harmony MCL')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.theme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      } else {
        Image($r('app.media.startIcon'))
          .width(28)
          .height(28)
          .borderRadius(7)
          .objectFit(ImageFit.Cover)

        Text('Hello!Harmony MCL')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.theme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }

      this.TopDownloadBadge()
    }
    .width('100%')
    .padding({
      left: 14,
      right: 14,
      top: this.chrome.topInset + 8,
      bottom: 10
    })
    .backgroundColor(this.store.theme.navBg)
    .border({ width: { bottom: 1 }, color: this.store.theme.divider })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  NarrowLayout() {
    Column() {
      this.NarrowTopBar()

      Stack() {
        // Official HarmonyOS 7 HdsTabs floating glass pill bar with Immersive Light Effect.
        HdsTabs({
          barPosition: BarPosition.End,
          index: this.currentTabIndex,
          controller: this.tabsController
        }) {
          TabContent() {
            HomeView({ store: this.store })
          }
          .tabBar(this.FloatingTabItem(LauncherTab.HOME, 0))

          TabContent() {
            VersionsView({ store: this.store })
          }
          .tabBar(this.FloatingTabItem(LauncherTab.VERSIONS, 1))

          TabContent() {
            DownloadView({ store: this.store })
          }
          .tabBar(this.FloatingTabItem(LauncherTab.DOWNLOADS, 2))

          TabContent() {
            ModsView({ store: this.store })
          }
          .tabBar(this.FloatingTabItem(LauncherTab.MODS, 3))

          TabContent() {
            SettingsView({ store: this.store })
          }
          .tabBar(this.FloatingTabItem(LauncherTab.SETTINGS, 4))
        }
        .width('100%')
        .height('100%')
        .vertical(false)
        .scrollable(false)
        .animationDuration(220)
        .barHeight(60)
        .barOverlap(true)
        .barFloatingStyle(this.buildFloatingBarStyle())
        .onChange((index: number) => {
          this.currentTabIndex = index;
          const target: LauncherTab = this.indexToTab(index);
          if (this.store.activeTab !== target && this.store.activeTab !== LauncherTab.ACCOUNTS) {
            this.store.navigate(target);
          }
        })

        // Accounts view overlays cleanly over the floating tab bar.
        if (this.store.activeTab === LauncherTab.ACCOUNTS) {
          Column() {
            AccountsView({ store: this.store })
          }
          .width('100%')
          .height('100%')
          .backgroundColor(this.store.theme.surfaceBg)
          .padding({ bottom: this.chrome.bottomInset })
        }
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor(this.store.theme.surfaceBg)
    }
    .width('100%')
    .height('100%')
  }

  build() {
    if (this.isWide) {
      this.WideLayout()
    } else {
      this.NarrowLayout()
    }
  }
}
