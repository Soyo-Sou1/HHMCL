import { common } from '@kit.AbilityKit';
import { picker } from '@kit.CoreFileKit';
import { CoreResult, LocalModInfo, ModLoaderType } from 'hmcl_core';
import { EmptyStateView } from '../../components/EmptyStateView';
import {
  LauncherStore,
  LauncherTab,
  launcherStore
} from '../../state/LauncherStore';

/**
 * Local Mod manager for the currently selected game instance.
 */
@ComponentV2
export struct ModsView {
  @Param store: LauncherStore = launcherStore;
  @Local searchKeyword: string = '';
  @Local sandboxPath: string = '';
  @Local showPathImport: boolean = false;
  @Local importing: boolean = false;
  @Local deleteTarget: LocalModInfo | undefined = undefined;

  aboutToAppear(): void {
    if (this.store.selectedInstance !== undefined) {
      this.store.refreshMods();
    }
  }

  private loaderLabel(loader: ModLoaderType): string {
    if (loader === ModLoaderType.FABRIC) {
      return 'Fabric';
    }
    if (loader === ModLoaderType.QUILT) {
      return 'Quilt';
    }
    if (loader === ModLoaderType.FORGE) {
      return 'Forge';
    }
    if (loader === ModLoaderType.NEOFORGE) {
      return 'NeoForge';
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
    return this.store.theme.textSecondary;
  }

  private filteredMods(): LocalModInfo[] {
    const needle: string = this.searchKeyword.trim().toLowerCase();
    if (needle.length === 0) {
      return this.store.currentMods;
    }
    const result: LocalModInfo[] = [];
    for (const mod of this.store.currentMods) {
      const haystack: string = `${mod.displayName} ${mod.modId} ${mod.fileName} ${mod.version} ${mod.authors.join(' ')}`.toLowerCase();
      if (haystack.indexOf(needle) >= 0) {
        result.push(mod);
      }
    }
    return result;
  }

  private formatSize(bytes: number): string {
    if (bytes >= 1024 * 1024) {
      return (bytes / (1024 * 1024)).toFixed(2) + ' MB';
    }
    if (bytes >= 1024) {
      return (bytes / 1024).toFixed(1) + ' KB';
    }
    return bytes.toString() + ' B';
  }

  private async toggleMod(mod: LocalModInfo, enabled: boolean): Promise<void> {
    await this.store.setModEnabled(mod, enabled);
  }

  private async pickModFile(): Promise<void> {
    if (this.importing) {
      return;
    }
    try {
      const hostContext: common.Context | undefined = this.getUIContext().getHostContext();
      if (hostContext === undefined) {
        this.store.showBanner('error', '无法获取应用上下文，不能打开文件选择器');
        return;
      }
      const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
      const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const documentPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) {
        this.store.showBanner('info', '未选择任何文件');
        return;
      }
      this.importing = true;
      await this.store.importModFromUri(uris[0]);
      this.importing = false;
    } catch (error) {
      this.importing = false;
      this.store.showBanner('warning', '文件选择已取消或无法读取所选文件');
    }
  }

  private async importBySandboxPath(): Promise<void> {
    if (this.importing) {
      return;
    }
    if (this.sandboxPath.trim().length === 0) {
      this.store.showBanner('warning', '请输入沙箱中的 .jar 文件路径');
      return;
    }
    this.importing = true;
    const result: CoreResult<LocalModInfo> =
      await this.store.importModFromSandboxPath(this.sandboxPath.trim());
    this.importing = false;
    if (result.ok) {
      this.sandboxPath = '';
    }
  }

  private async confirmDelete(): Promise<void> {
    if (this.deleteTarget === undefined) {
      return;
    }
    const target: LocalModInfo = this.deleteTarget;
    this.deleteTarget = undefined;
    await this.store.deleteMod(target);
  }

  @Builder
  ModCard(mod: LocalModInfo) {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(mod.displayName.length > 0 ? mod.displayName : mod.fileName)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(mod.enabled ? this.store.theme.textPrimary : this.store.theme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (mod.version.length > 0) {
              Text(mod.version)
                .fontSize(11)
                .fontColor(this.store.theme.textSecondary)
                .maxLines(1)
            }
          }
          .width('100%')
          Row({ space: 6 }) {
            Text(this.loaderLabel(mod.loader))
              .fontSize(10)
              .fontColor('#FFFFFF')
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .backgroundColor(this.loaderColor(mod.loader))
              .borderRadius(8)
            Text(mod.modId)
              .fontSize(11)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: mod.enabled })
          .selectedColor(this.store.theme.primary)
          .onChange((isOn: boolean) => {
            this.toggleMod(mod, isOn);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      if (mod.authors.length > 0) {
        Text(`作者: ${mod.authors.join(', ')}`)
          .fontSize(11)
          .fontColor(this.store.theme.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (mod.description.length > 0) {
        Text(mod.description)
          .fontSize(12)
          .fontColor(this.store.theme.textSecondary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .lineHeight(18)
          .width('100%')
      }
      Row({ space: 8 }) {
        Text(`${mod.fileName} · ${this.formatSize(mod.fileSizeBytes)} · ${mod.enabled ? '已启用' : '已禁用'}`)
          .fontSize(11)
          .fontColor(this.store.theme.textSecondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Button('删除')
          .height(28)
          .fontSize(11)
          .fontColor(this.store.theme.danger)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(14)
          .padding({ left: 10, right: 10 })
          .onClick(() => {
            this.deleteTarget = mod;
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
    .opacity(mod.enabled ? 1 : 0.78)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('Mod 管理')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(this.store.selectedInstance !== undefined
              ? `当前实例: ${this.store.selectedInstance.id} · MC ${this.store.selectedInstance.minecraftVersion}`
              : '尚未选择游戏实例')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Button('刷新')
            .height(34)
            .fontSize(12)
            .fontColor(this.store.theme.primary)
            .backgroundColor(this.store.theme.cardBg)
            .borderRadius(17)
            .padding({ left: 12, right: 12 })
            .onClick(() => {
              this.store.refreshMods();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.store.selectedInstance === undefined) {
          EmptyStateView({
            store: this.store,
            title: '请先选择游戏实例',
            description: 'Mod 管理需要绑定到一个已安装的游戏版本，前往版本页选择或安装版本。',
            actionText: '前往版本管理',
            onAction: () => {
              this.store.navigate(LauncherTab.VERSIONS);
            }
          })
        } else {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(`已安装 ${this.store.currentMods.length} 个 Mod`)
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.store.theme.textPrimary)
                Text(this.store.getSelectedModsDir())
                  .fontSize(11)
                  .fontColor(this.store.theme.textSecondary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Text(this.store.selectedInstance.modLoader === ModLoaderType.VANILLA
                ? '原版实例'
                : `${this.store.selectedInstance.modLoader}`)
                .fontSize(11)
                .fontColor(this.store.theme.primary)
                .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                .backgroundColor(this.store.theme.surfaceBg)
                .borderRadius(9)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            Row({ space: 8 }) {
              Button(this.importing ? '导入中...' : '文件选择器导入 .jar')
                .height(38)
                .fontSize(12)
                .fontColor('#FFFFFF')
                .backgroundColor(this.store.theme.primary)
                .borderRadius(19)
                .layoutWeight(1)
                .enabled(!this.importing)
                .onClick(() => {
                  this.pickModFile();
                })
              Button(this.showPathImport ? '收起路径导入' : '沙箱路径导入')
                .height(38)
                .fontSize(12)
                .fontColor(this.store.theme.primary)
                .backgroundColor(this.store.theme.surfaceBg)
                .borderRadius(19)
                .layoutWeight(1)
                .onClick(() => {
                  this.showPathImport = !this.showPathImport;
                })
            }
            .width('100%')
            if (this.showPathImport) {
              Column({ space: 6 }) {
                Text('沙箱路径导入兜底：输入应用可访问的 .jar 文件完整路径（例如通过文件选择器/沙箱同步后的路径）。')
                  .fontSize(11)
                  .fontColor(this.store.theme.textSecondary)
                  .lineHeight(16)
                  .width('100%')
                Row({ space: 8 }) {
                  TextInput({ placeholder: '/data/storage/.../my-mod.jar', text: this.sandboxPath })
                    .height(40)
                    .fontSize(12)
                    .fontColor(this.store.theme.textPrimary)
                    .placeholderColor(this.store.theme.textSecondary)
                    .backgroundColor(this.store.theme.surfaceBg)
                    .borderRadius(10)
                    .layoutWeight(1)
                    .onChange((value: string) => {
                      this.sandboxPath = value;
                    })
                  Button(this.importing ? '导入中' : '导入')
                    .height(40)
                    .fontSize(12)
                    .fontColor('#FFFFFF')
                    .backgroundColor(this.store.theme.primary)
                    .borderRadius(12)
                    .padding({ left: 14, right: 14 })
                    .enabled(!this.importing)
                    .onClick(() => {
                      this.importBySandboxPath();
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(10)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(10)
            }
          }
          .width('100%')
          .padding(12)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(this.store.theme.cardBg)
          .borderRadius(14)
          .border({ width: 1, color: this.store.theme.borderColor })

          TextInput({ placeholder: '搜索名称 / Mod ID / 作者 / 文件名', text: this.searchKeyword })
            .height(42)
            .fontSize(13)
            .fontColor(this.store.theme.textPrimary)
            .placeholderColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.cardBg)
            .borderRadius(12)
            .width('100%')
            .onChange((value: string) => {
              this.searchKeyword = value;
            })

          if (this.store.modsLoading) {
            Row({ space: 8 }) {
              LoadingProgress()
                .width(22)
                .height(22)
                .color(this.store.theme.primary)
              Text('正在扫描 Mods 目录并解析元数据...')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
            }
            .width('100%')
            .padding(18)
            .justifyContent(FlexAlign.Center)
          } else if (this.filteredMods().length === 0) {
            EmptyStateView({
              store: this.store,
              title: this.store.currentMods.length === 0 ? '当前实例没有 Mod' : '没有匹配的 Mod',
              description: this.store.currentMods.length === 0
                ? '点击上方“文件选择器导入 .jar”添加 Mod；也支持 .jar.disabled 文件。'
                : '换一个关键词试试，或清空搜索框查看全部 Mod。',
              actionText: this.store.currentMods.length === 0 ? '选择 .jar 文件导入' : '',
              onAction: () => {
                this.pickModFile();
              }
            })
          } else {
            Scroll() {
              Column({ space: 8 }) {
                ForEach(this.filteredMods(), (mod: LocalModInfo) => {
                  this.ModCard(mod)
                }, (mod: LocalModInfo) => mod.filePath)
              }
              .width('100%')
              .padding({ bottom: 108 })
            }
            .layoutWeight(1)
            .width('100%')
            .scrollBar(BarState.Auto)
          }
        }
      }
      .width('100%')
      .height('100%')
      .padding(16)
      .alignItems(HorizontalAlign.Start)

      if (this.deleteTarget !== undefined) {
        Stack({ alignContent: Alignment.Center }) {
          Row()
            .width('100%')
            .height('100%')
            .backgroundColor('#88000000')
            .onClick(() => {
              this.deleteTarget = undefined;
            })
          Column({ space: 12 }) {
            Text('确认删除 Mod')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(`将永久删除 Mod 文件：\n${this.deleteTarget.displayName}\n${this.deleteTarget.fileName}`)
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
                  this.deleteTarget = undefined;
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
    }
    .width('100%')
    .height('100%')
  }
}
