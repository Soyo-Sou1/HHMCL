import { BusinessError } from '@kit.BasicServicesKit';
import { GameInstance, ModLoaderType, VersionIsolationMode } from 'hmcl_core';
import { AccountAvatarCard } from '../../components/AccountAvatarCard';
import { EmptyStateView } from '../../components/EmptyStateView';
import { IconButton, IconTile, SectionHeader, SoftBadge } from '../../components/HmclUi';
import {
  LauncherStore,
  LauncherTab,
  launcherStore
} from '../../state/LauncherStore';
import { HMCL_RADIUS_CARD, HMCL_RADIUS_HERO, HMCL_RADIUS_INNER } from '../../theme/HmclTheme';

/**
 * UI 2.0 HMCL-style launcher home page:
 * - Gradient Hero card centering the active game instance & primary Launch CTA.
 * - Native SymbolGlyph quick actions and clean environment telemetry badges.
 */
@ComponentV2
export struct HomeView {
  @Param store: LauncherStore = launcherStore;
  @Local showVersionPicker: boolean = false;

  private loaderLabel(loader: ModLoaderType): string {
    if (loader === ModLoaderType.FABRIC) {
      return 'Fabric';
    }
    if (loader === ModLoaderType.QUILT) {
      return 'Quilt';
    }
    if (loader === ModLoaderType.NEOFORGE) {
      return 'NeoForge';
    }
    if (loader === ModLoaderType.FORGE) {
      return 'Forge';
    }
    if (loader === ModLoaderType.VANILLA) {
      return 'Vanilla';
    }
    return '未知加载器';
  }

  private async selectVersion(instanceId: string): Promise<void> {
    const ok: boolean = await this.store.selectInstance(instanceId);
    if (ok) {
      this.showVersionPicker = false;
      this.store.showBanner('success', `当前版本已切换为 ${instanceId}`);
    }
  }

  private async launchGame(): Promise<void> {
    await this.store.runLaunchPreflight();
  }

  private returnToGameInstance(): void {
    try {
      this.getUIContext().getRouter().pushUrl({ url: 'pages/GamePage' }).catch((err: BusinessError) => {
        this.store.showBanner('error', `返回游戏实例失败：${err.code} ${err.message}`);
      });
    } catch (error) {
      this.store.showBanner('error', `返回游戏实例失败：${String(error)}`);
    }
  }

  private runningInstanceCtaText(): string {
    if (this.store.activeGameVersionId.length > 0) {
      return `返回游戏实例 · ${this.store.activeGameVersionId}`;
    }
    return '返回游戏实例';
  }

  @Builder
  EnvironmentPill(label: string, value: string, accent: string, bg: string) {
    Column({ space: 2 }) {
      Text(label)
        .fontSize(10)
        .fontColor(this.store.theme.textSecondary)
      Text(value)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(accent)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(bg)
    .borderRadius(12)
  }

  @Builder
  VersionPickerOverlay() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(this.store.theme.scrim)
        .onClick(() => {
          this.showVersionPicker = false;
        })

      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Text('切换游戏版本')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.theme.textPrimary)
            .layoutWeight(1)
          IconButton({
            store: this.store,
            icon: $r('sys.symbol.xmark'),
            boxSize: 32,
            iconSize: 15,
            onTap: () => {
              this.showVersionPicker = false;
            }
          })
        }
        .width('100%')

        Scroll() {
          Column({ space: 8 }) {
            if (this.store.gameInstances.length === 0) {
              Text('暂无已安装版本，请先前往下载页安装游戏。')
                .fontSize(13)
                .fontColor(this.store.theme.textSecondary)
                .padding(16)
            } else {
              ForEach(this.store.gameInstances, (instance: GameInstance) => {
                Row({ space: 10 }) {
                  Column({ space: 3 }) {
                    Text(instance.id)
                      .fontSize(14)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.store.theme.textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`MC ${instance.minecraftVersion} · ${this.loaderLabel(instance.modLoader)} · ${instance.modCount} 个 Mod`)
                      .fontSize(12)
                      .fontColor(this.store.theme.textSecondary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  if (this.store.selectedInstance !== undefined &&
                    this.store.selectedInstance.id === instance.id) {
                    SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
                      .fontSize(20)
                      .fontColor([this.store.theme.success])
                  }
                }
                .width('100%')
                .padding(12)
                .backgroundColor(this.store.theme.surfaceNested)
                .borderRadius(HMCL_RADIUS_INNER)
                .onClick(() => {
                  this.selectVersion(instance.id);
                })
              }, (instance: GameInstance) => instance.id)
            }
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 360 })
        .scrollBar(BarState.Off)
        .width('100%')
      }
      .width('90%')
      .constraintSize({ maxWidth: 480 })
      .padding(16)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(HMCL_RADIUS_CARD)
      .border({ width: 1, color: this.store.theme.borderColor })
      .shadow({ radius: 24, color: this.store.theme.shadow, offsetX: 0, offsetY: 8 })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Scroll() {
        Column({ space: 14 }) {
          if (this.store.initializationError.length > 0) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.exclamationmark_triangle_fill'))
                .fontSize(16)
                .fontColor([this.store.theme.danger])
              Text(this.store.initializationError)
                .fontSize(12)
                .fontColor(this.store.theme.danger)
                .layoutWeight(1)
            }
            .width('100%')
            .padding(12)
            .backgroundColor(this.store.theme.dangerSoft)
            .borderRadius(HMCL_RADIUS_INNER)
          }

          // Hero Launch Card.
          Column({ space: 14 }) {
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text('HHMCL · HELLO!HARMONY MC')
                  .fontSize(11)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#CCFFFFFF')
                  .letterSpacing(0.8)
                Text(this.store.selectedInstance !== undefined
                  ? this.store.selectedInstance.id
                  : '准备好开启方块世界了吗')
                  .fontSize(22)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              if (this.store.isGameInstanceRunning()) {
                Text('运行中')
                  .fontSize(11)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                  .backgroundColor('#CC1F9D55')
                  .borderRadius(12)
              }

              if (this.store.selectedInstance !== undefined) {
                Text(this.loaderLabel(this.store.selectedInstance.modLoader))
                  .fontSize(11)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                  .backgroundColor('#33FFFFFF')
                  .borderRadius(12)
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)

            if (this.store.selectedInstance !== undefined) {
              Row({ space: 8 }) {
                Text(`MC ${this.store.selectedInstance.minecraftVersion}`)
                  .fontSize(12)
                  .fontColor('#E6FFFFFF')
                Text('·')
                  .fontSize(12)
                  .fontColor('#99FFFFFF')
                Text(`${this.store.selectedInstance.modCount} 个 Mod`)
                  .fontSize(12)
                  .fontColor('#E6FFFFFF')
                Text('·')
                  .fontSize(12)
                  .fontColor('#99FFFFFF')
                Text(this.store.selectedInstance.settings.isolationMode === VersionIsolationMode.ISOLATED
                  ? '版本隔离' : '共享目录')
                  .fontSize(12)
                  .fontColor('#E6FFFFFF')
              }
              .width('100%')
            } else {
              Text('在「下载」中心获取原版 Minecraft 或 Fabric 加载器，支持 BMCLAPI 国内高速加速。')
                .fontSize(12)
                .fontColor('#D9FFFFFF')
                .lineHeight(18)
                .width('100%')
            }

            // Primary Launch / Return-to-Instance CTA.
            Row({ space: 10 }) {
              if (this.store.isGameInstanceRunning()) {
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.play_fill'))
                    .fontSize(18)
                    .fontColor(['#1F9D55'])
                  Text(this.runningInstanceCtaText())
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#1F9D55')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .height(48)
                .layoutWeight(1)
                .padding({ left: 14, right: 14 })
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
                .backgroundColor('#FFFFFF')
                .borderRadius(16)
                .onClick(() => {
                  this.returnToGameInstance();
                })
              } else {
                Row({ space: 8 }) {
                  SymbolGlyph($r('sys.symbol.play_fill'))
                    .fontSize(18)
                    .fontColor([this.store.theme.primary])
                  Text(this.store.launchPreflightBusy ? '正在生成启动预检...' : '启动游戏 / 预检')
                    .fontSize(16)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.store.theme.primary)
                    .maxLines(1)
                }
                .height(48)
                .layoutWeight(1)
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
                .backgroundColor('#FFFFFF')
                .borderRadius(16)
                .opacity(this.store.launchPreflightBusy ? 0.7 : 1)
                .onClick(() => {
                  if (!this.store.launchPreflightBusy) {
                    this.launchGame();
                  }
                })
              }

              if (this.store.gameInstances.length > 0) {
                Row() {
                  SymbolGlyph($r('sys.symbol.square_grid_2x2'))
                    .fontSize(18)
                    .fontColor(['#FFFFFF'])
                }
                .width(48)
                .height(48)
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
                .backgroundColor('#2EFFFFFF')
                .borderRadius(16)
                .onClick(() => {
                  this.showVersionPicker = true;
                })
              }
            }
            .width('100%')
          }
          .width('100%')
          .padding(18)
          .alignItems(HorizontalAlign.Start)
          .borderRadius(HMCL_RADIUS_HERO)
          .linearGradient({
            angle: 135,
            colors: [[this.store.theme.heroStart, 0.0], [this.store.theme.heroEnd, 1.0]]
          })
          .shadow({ radius: 22, color: this.store.theme.shadow, offsetX: 0, offsetY: 8 })

          // Account Card.
          AccountAvatarCard({
            store: this.store,
            onSwitch: () => {
              this.store.openAccounts();
            }
          })

          if (this.store.selectedInstance === undefined) {
            EmptyStateView({
              store: this.store,
              icon: $r('sys.symbol.arrow_down_circle'),
              title: '尚未安装游戏版本',
              description: '前往下载中心安装原版 Minecraft 或 Fabric 加载器，安装完成后即可一键启动预检。',
              actionText: '前往下载游戏',
              compact: true,
              onAction: () => {
                this.store.navigate(LauncherTab.DOWNLOADS);
              }
            })
          }

          // Device Runtime Telemetry Card.
          Column({ space: 12 }) {
            SectionHeader({
              store: this.store,
              icon: $r('sys.symbol.bolt_fill'),
              title: '设备运行环境',
              subtitle: `已注册 JDK：${this.store.javaRuntimes.length} 个`,
              actionText: this.store.probeRefreshing ? '探测中' : '刷新',
              actionIcon: $r('sys.symbol.arrow_clockwise'),
              actionEnabled: !this.store.probeRefreshing,
              onAction: () => {
                this.store.refreshProbe();
              }
            })

            if (this.store.runtimeReport !== undefined) {
              Row({ space: 8 }) {
                this.EnvironmentPill(
                  '架构',
                  this.store.runtimeReport.abi,
                  this.store.theme.primary,
                  this.store.theme.primarySoft
                )
                this.EnvironmentPill(
                  'JIT 权限',
                  this.store.runtimeReport.jitAllowed ? '已允许' : '受限',
                  this.store.runtimeReport.jitAllowed ? this.store.theme.success : this.store.theme.warning,
                  this.store.runtimeReport.jitAllowed ? this.store.theme.successSoft : this.store.theme.warningSoft
                )
                this.EnvironmentPill(
                  '内存',
                  `${Math.round(this.store.runtimeReport.totalMemoryMb / 1024)} GB`,
                  this.store.theme.textPrimary,
                  this.store.theme.surfaceNested
                )
              }
              .width('100%')

              Text(`${this.store.runtimeReport.libcType} · ${this.store.runtimeReport.phase} · ${this.store.runtimeReport.diagnostics}`)
                .fontSize(11)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(16)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            } else {
              Text(this.store.probeRefreshing ? '正在探测 Native Runtime...' : '暂无探针数据，点击右上角刷新重试。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
            }
          }
          .width('100%')
          .padding(16)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(this.store.theme.cardBg)
          .borderRadius(HMCL_RADIUS_CARD)
          .border({ width: 1, color: this.store.theme.borderColor })

          if (this.store.lastLaunchResult !== undefined) {
            Column({ space: 6 }) {
              Row({ space: 8 }) {
                Text('最近一次启动预检')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.store.theme.textPrimary)
                  .layoutWeight(1)
                SoftBadge({
                  text: this.store.lastLaunchResult.code,
                  textColor: this.store.theme.success,
                  bgColor: this.store.theme.successSoft
                })
              }
              .width('100%')

              Text(this.store.lastLaunchResult.specValidationSummary)
                .fontSize(12)
                .fontColor(this.store.theme.textPrimary)
                .lineHeight(18)
              Text(this.store.lastLaunchResult.message)
                .fontSize(11)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(16)
            }
            .width('100%')
            .padding(14)
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(this.store.theme.cardBg)
            .borderRadius(HMCL_RADIUS_CARD)
            .border({ width: 1, color: this.store.theme.borderColor })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 108 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)

      if (this.showVersionPicker) {
        this.VersionPickerOverlay()
      }
    }
    .width('100%')
    .height('100%')
  }
}
