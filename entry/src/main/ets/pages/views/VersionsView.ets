import { common } from '@kit.AbilityKit';
import {
  CoreResult,
  GameInstance,
  ModLoaderType,
  ModpackInspectInfo,
  VersionIsolationMode
} from 'hmcl_core';
import { EmptyStateView } from '../../components/EmptyStateView';
import { ExportModpackDialog, ImportModpackDialog } from '../../components/ModpackDialogs';
import {
  LauncherStore,
  LauncherTab,
  ModpackPickResult,
  launcherStore
} from '../../state/LauncherStore';
import { VersionDetailSheet } from './VersionDetailSheet';

/**
 * Installed game versions list with quick switch, detail settings, Mod entry
 * and removal confirmation.
 */
@ComponentV2
export struct VersionsView {
  @Param store: LauncherStore = launcherStore;
  @Local editingInstance: GameInstance | undefined = undefined;
  @Local deleteTargetId: string = '';
  @Local refreshing: boolean = false;
  @Local pickingModpack: boolean = false;
  @Local importDialogVisible: boolean = false;
  @Local importInfo: ModpackInspectInfo | undefined = undefined;
  @Local importArchivePath: string = '';
  @Local exportInstance: GameInstance | undefined = undefined;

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

  private loaderColor(loader: ModLoaderType): string {
    if (loader === ModLoaderType.FABRIC) {
      return '#C68A00';
    }
    if (loader === ModLoaderType.NEOFORGE) {
      return '#D35400';
    }
    if (loader === ModLoaderType.FORGE) {
      return '#8E44AD';
    }
    if (loader === ModLoaderType.QUILT) {
      return '#16A085';
    }
    return this.store.theme.primary;
  }

  private async refresh(): Promise<void> {
    this.refreshing = true;
    await this.store.refreshInstances();
    await this.store.refreshMods();
    this.refreshing = false;
  }

  private async useInstance(instanceId: string): Promise<void> {
    const ok: boolean = await this.store.selectInstance(instanceId);
    if (ok) {
      this.store.showBanner('success', `当前版本已切换为 ${instanceId}`);
    }
  }

  private async openMods(instanceId: string): Promise<void> {
    const ok: boolean = await this.store.selectInstance(instanceId);
    if (ok) {
      this.store.navigate(LauncherTab.MODS);
      await this.store.refreshMods();
    }
  }

  private async confirmDelete(): Promise<void> {
    if (this.deleteTargetId.length === 0) {
      return;
    }
    const target: string = this.deleteTargetId;
    this.deleteTargetId = '';
    const result: CoreResult<boolean> = await this.store.deleteInstance(target);
    if (!result.ok) {
      this.store.showBanner('error', `删除版本失败: ${result.error !== undefined ? result.error.message : '未知错误'}`);
    }
  }

  private async pickModpack(): Promise<void> {
    if (this.pickingModpack) {
      return;
    }
    let hostContext: common.Context | undefined = undefined;
    try {
      hostContext = this.getUIContext().getHostContext() as common.Context | undefined;
    } catch (error) {
      hostContext = undefined;
    }
    if (hostContext === undefined) {
      this.store.showBanner('warning', '无法访问文件选择器');
      return;
    }
    this.pickingModpack = true;
    const result: CoreResult<ModpackPickResult | undefined> =
      await this.store.pickModpackArchive(hostContext);
    this.pickingModpack = false;
    if (result.ok && result.data !== undefined) {
      this.importInfo = result.data.info;
      this.importArchivePath = result.data.archivePath;
      this.importDialogVisible = true;
    } else if (!result.ok) {
      this.store.showBanner('error',
        result.error !== undefined ? result.error.message : '解析整合包失败');
    }
  }

  private closeImportDialog(): void {
    this.importDialogVisible = false;
    this.importInfo = undefined;
    this.importArchivePath = '';
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('游戏版本')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(`已安装 ${this.store.gameInstances.length} 个版本 · 点击“使用”切换当前实例`)
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Button(this.pickingModpack ? '解析中' : '导入整合包')
            .height(34)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor(this.pickingModpack
              ? this.store.theme.primaryDark : this.store.theme.primary)
            .borderRadius(17)
            .padding({ left: 12, right: 12 })
            .enabled(!this.pickingModpack)
            .onClick(() => {
              this.pickModpack();
            })
          Button(this.refreshing ? '刷新中' : '刷新')
            .height(34)
            .fontSize(12)
            .fontColor(this.store.theme.primary)
            .backgroundColor(this.store.theme.cardBg)
            .borderRadius(17)
            .padding({ left: 12, right: 12 })
            .onClick(() => {
              this.refresh();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.store.gameInstances.length === 0) {
          EmptyStateView({
            store: this.store,
            title: '还没有游戏版本',
            description: '前往下载页安装原版 Minecraft 或 Fabric Loader，安装完成后会显示在这里。',
            actionText: '去下载游戏',
            onAction: () => {
              this.store.navigate(LauncherTab.DOWNLOADS);
            }
          })
        } else {
          Scroll() {
            Column({ space: 10 }) {
              ForEach(this.store.gameInstances, (instance: GameInstance) => {
                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    Column({ space: 3 }) {
                      Row({ space: 6 }) {
                        Text(instance.id)
                          .fontSize(15)
                          .fontWeight(FontWeight.Medium)
                          .fontColor(this.store.theme.textPrimary)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(this.loaderLabel(instance.modLoader))
                          .fontSize(11)
                          .fontColor('#FFFFFF')
                          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                          .backgroundColor(this.loaderColor(instance.modLoader))
                          .borderRadius(8)
                      }
                      .width('100%')
                      Text(`MC ${instance.minecraftVersion} · ${instance.modCount} 个 Mod · ${instance.settings.isolationMode === VersionIsolationMode.ISOLATED ? '版本隔离' : '共享目录'}`)
                        .fontSize(12)
                        .fontColor(this.store.theme.textSecondary)
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                    if (this.store.selectedInstance !== undefined &&
                      this.store.selectedInstance.id === instance.id) {
                      Text('当前')
                        .fontSize(11)
                        .fontColor('#FFFFFF')
                        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                        .backgroundColor(this.store.theme.success)
                        .borderRadius(9)
                    }
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
                  Text(instance.gameDir)
                    .fontSize(11)
                    .fontColor(this.store.theme.textSecondary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Row({ space: 6 }) {
                    Button(instance.settings.isolationMode === VersionIsolationMode.ISOLATED ? '已隔离' : '共享目录')
                      .height(32)
                      .fontSize(11)
                      .fontColor(this.store.theme.textSecondary)
                      .backgroundColor(this.store.theme.surfaceBg)
                      .borderRadius(16)
                      .padding({ left: 10, right: 10 })
                      .onClick(() => {
                        this.editingInstance = instance;
                      })
                    Button('配置')
                      .height(32)
                      .fontSize(11)
                      .fontColor(this.store.theme.primary)
                      .backgroundColor(this.store.theme.surfaceBg)
                      .borderRadius(16)
                      .padding({ left: 10, right: 10 })
                      .onClick(() => {
                        this.editingInstance = instance;
                      })
                    Button('Mod')
                      .height(32)
                      .fontSize(11)
                      .fontColor(this.store.theme.primary)
                      .backgroundColor(this.store.theme.surfaceBg)
                      .borderRadius(16)
                      .padding({ left: 10, right: 10 })
                      .onClick(() => {
                        this.openMods(instance.id);
                      })
                    Button('导出整合包')
                      .height(32)
                      .fontSize(11)
                      .fontColor(this.store.theme.primary)
                      .backgroundColor(this.store.theme.surfaceBg)
                      .borderRadius(16)
                      .padding({ left: 10, right: 10 })
                      .onClick(() => {
                        this.exportInstance = instance;
                      })
                    Blank()
                    if (this.store.selectedInstance === undefined ||
                      this.store.selectedInstance.id !== instance.id) {
                      Button('使用')
                        .height(32)
                        .fontSize(11)
                        .fontColor('#FFFFFF')
                        .backgroundColor(this.store.theme.primary)
                        .borderRadius(16)
                        .padding({ left: 12, right: 12 })
                        .onClick(() => {
                          this.useInstance(instance.id);
                        })
                    }
                    Button('删除')
                      .height(32)
                      .fontSize(11)
                      .fontColor(this.store.theme.danger)
                      .backgroundColor(this.store.theme.surfaceBg)
                      .borderRadius(16)
                      .padding({ left: 10, right: 10 })
                      .onClick(() => {
                        this.deleteTargetId = instance.id;
                      })
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)
                }
                .width('100%')
                .padding(12)
                .alignItems(HorizontalAlign.Start)
                .backgroundColor(this.store.theme.cardBg)
                .borderRadius(14)
                .border({ width: 1, color: this.store.theme.borderColor })
              }, (instance: GameInstance) => instance.id)
            }
            .width('100%')
            .padding({ bottom: 108 })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Auto)
        }
      }
      .width('100%')
      .height('100%')
      .padding(16)
      .alignItems(HorizontalAlign.Start)

      if (this.editingInstance !== undefined) {
        VersionDetailSheet({
          store: this.store,
          instance: this.editingInstance,
          onClose: () => {
            this.editingInstance = undefined;
          },
          onSaved: () => {
            this.editingInstance = undefined;
          }
        })
      }

      if (this.deleteTargetId.length > 0) {
        Stack({ alignContent: Alignment.Center }) {
          Row()
            .width('100%')
            .height('100%')
            .backgroundColor('#88000000')
            .onClick(() => {
              this.deleteTargetId = '';
            })
          Column({ space: 12 }) {
            Text('确认删除版本')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(`将永久删除版本目录、配置以及该版本隔离的 Mod：\n${this.deleteTargetId}\n此操作不可恢复。`)
              .fontSize(13)
              .fontColor(this.store.theme.textSecondary)
              .lineHeight(20)
              .width('100%')
            Row({ space: 8 }) {
              Button('取消')
                .height(38)
                .fontSize(13)
                .fontColor(this.store.theme.textSecondary)
                .backgroundColor(this.store.theme.surfaceBg)
                .borderRadius(19)
                .layoutWeight(1)
                .onClick(() => {
                  this.deleteTargetId = '';
                })
              Button('确认删除')
                .height(38)
                .fontSize(13)
                .fontColor('#FFFFFF')
                .backgroundColor(this.store.theme.danger)
                .borderRadius(19)
                .layoutWeight(1)
                .onClick(() => {
                  this.confirmDelete();
                })
            }
            .width('100%')
          }
          .width('88%')
          .constraintSize({ maxWidth: 460 })
          .padding(16)
          .backgroundColor(this.store.theme.cardBg)
          .borderRadius(16)
          .border({ width: 1, color: this.store.theme.borderColor })
        }
        .width('100%')
        .height('100%')
      }

      if (this.importDialogVisible) {
        ImportModpackDialog({
          store: this.store,
          info: this.importInfo,
          archivePath: this.importArchivePath,
          onClose: () => {
            this.closeImportDialog();
          }
        })
      }

      if (this.exportInstance !== undefined) {
        ExportModpackDialog({
          store: this.store,
          instance: this.exportInstance,
          onClose: () => {
            this.exportInstance = undefined;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
