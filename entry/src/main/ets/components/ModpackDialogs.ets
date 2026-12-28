import { common } from '@kit.AbilityKit';
import {
  GameInstance,
  ModLoaderType,
  ModpackExportOptions,
  ModpackInspectInfo
} from 'hmcl_core';
import { LauncherStore, launcherStore } from '../state/LauncherStore';

function formatKindLabel(format: string): string {
  if (format === 'mrpack') {
    return 'Modrinth (.mrpack)';
  }
  if (format === 'mcbbs') {
    return 'HMCL / MCBBS (.zip)';
  }
  if (format === 'curseforge') {
    return 'CurseForge (.zip)';
  }
  return format;
}

function modLoaderLabel(loader: ModLoaderType): string {
  if (loader === ModLoaderType.FABRIC) {
    return 'Fabric';
  }
  if (loader === ModLoaderType.FORGE) {
    return 'Forge';
  }
  if (loader === ModLoaderType.NEOFORGE) {
    return 'NeoForge';
  }
  if (loader === ModLoaderType.QUILT) {
    return 'Quilt';
  }
  return '原版';
}

@ComponentV2
export struct ImportModpackDialog {
  @Param store: LauncherStore = launcherStore;
  @Param info: ModpackInspectInfo | undefined = undefined;
  @Param archivePath: string = '';
  @Event onClose: () => void = () => {
  };

  @Local instanceName: string = '';
  @Local busy: boolean = false;
  @Local errorText: string = '';

  aboutToAppear(): void {
    if (this.info !== undefined && this.info.name.trim().length > 0) {
      this.instanceName = this.info.name.trim();
    }
  }

  private async startImport(): Promise<void> {
    if (this.busy || this.info === undefined || this.archivePath.length === 0) {
      return;
    }
    if (this.instanceName.trim().length === 0) {
      this.errorText = '请输入实例名称';
      return;
    }
    this.busy = true;
    this.errorText = '';
    const result = await this.store.importModpackArchive(this.archivePath, this.instanceName.trim());
    this.busy = false;
    if (result.ok) {
      this.onClose();
    } else {
      this.errorText = result.error !== undefined ? result.error.message : '导入整合包失败';
    }
  }

  @Builder
  InfoLine(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(11)
        .fontColor(this.store.theme.textSecondary)
        .width(64)
      Text(value.length > 0 ? value : '—')
        .fontSize(12)
        .fontColor(this.store.theme.textPrimary)
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          if (!this.busy) {
            this.onClose();
          }
        })
      if (this.info !== undefined) {
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Text('导入整合包')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Blank()
            Button('关闭')
              .height(32)
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(16)
              .enabled(!this.busy)
              .onClick(() => {
                this.onClose();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Scroll() {
            Column({ space: 10 }) {
              Column({ space: 6 }) {
                this.InfoLine('名称', this.info.name)
                this.InfoLine('格式', formatKindLabel(this.info.format))
                this.InfoLine('版本', this.info.version)
                this.InfoLine('作者', this.info.author)
                this.InfoLine('简介', this.info.description)
                this.InfoLine('Minecraft', this.info.minecraftVersion)
                this.InfoLine('加载器', modLoaderLabel(this.info.loaderType) +
                  (this.info.loaderVersion.length > 0 ? ' ' + this.info.loaderVersion : ''))
                this.InfoLine('远程文件', `${this.info.fileCount} 个`)
              }
              .width('100%')
              .padding(12)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(12)

              Column({ space: 5 }) {
                Text('实例名称')
                  .fontSize(12)
                  .fontColor(this.store.theme.textSecondary)
                TextInput({ placeholder: '为新实例起个名字', text: this.instanceName })
                  .height(42)
                  .fontSize(13)
                  .fontColor(this.store.theme.textPrimary)
                  .placeholderColor(this.store.theme.textSecondary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(10)
                  .maxLength(48)
                  .enabled(!this.busy)
                  .onChange((value: string) => {
                    this.instanceName = value;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Text('将自动安装原版 Minecraft 与对应加载器，下载远程文件并复制 overrides / client-overrides。CurseForge 中仅有 projectID / fileID 的文件不会猜测下载地址，会在完成报告中如实汇总。')
                .fontSize(11)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(17)
                .width('100%')
            }
            .width('100%')
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Auto)

          if (this.errorText.length > 0) {
            Text(this.errorText)
              .fontSize(12)
              .fontColor(this.store.theme.danger)
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }

          Row({ space: 8 }) {
            Button('取消')
              .height(40)
              .fontSize(13)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(20)
              .layoutWeight(1)
              .enabled(!this.busy)
              .onClick(() => {
                this.onClose();
              })
            Button(this.busy ? '导入中...' : '开始导入')
              .height(40)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .backgroundColor(this.store.theme.primary)
              .borderRadius(20)
              .layoutWeight(1)
              .enabled(!this.busy)
              .onClick(() => {
                this.startImport();
              })
          }
          .width('100%')
        }
        .width('92%')
        .height('84%')
        .constraintSize({ maxWidth: 580 })
        .padding(16)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(18)
        .border({ width: 1, color: this.store.theme.borderColor })
      }
    }
    .width('100%')
    .height('100%')
  }
}

@ComponentV2
export struct ExportModpackDialog {
  @Param store: LauncherStore = launcherStore;
  @Param instance: GameInstance | undefined = undefined;
  @Event onClose: () => void = () => {
  };

  @Local packName: string = '';
  @Local packVersion: string = '1.0.0';
  @Local packAuthor: string = '';
  @Local packDescription: string = '';
  @Local exportFormat: string = 'hmcl';
  @Local includeConfig: boolean = true;
  @Local includeResourcePacks: boolean = true;
  @Local includeShaderPacks: boolean = true;
  @Local includeSaves: boolean = false;
  @Local busy: boolean = false;
  @Local errorText: string = '';

  aboutToAppear(): void {
    if (this.instance !== undefined) {
      this.packName = this.instance.id;
    }
    if (this.store.selectedAccount !== undefined) {
      this.packAuthor = this.store.selectedAccount.username;
    }
  }

  private async doExport(): Promise<void> {
    if (this.busy || this.instance === undefined) {
      return;
    }
    if (this.packName.trim().length === 0) {
      this.errorText = '请输入整合包名称';
      return;
    }
    let hostContext: common.Context | undefined = undefined;
    try {
      hostContext = this.getUIContext().getHostContext() as common.Context | undefined;
    } catch (error) {
      hostContext = undefined;
    }
    if (hostContext === undefined) {
      this.errorText = '无法获取文件选择器上下文';
      return;
    }
    this.busy = true;
    this.errorText = '';
    const options: ModpackExportOptions = {
      format: this.exportFormat,
      name: this.packName.trim(),
      version: this.packVersion.trim(),
      author: this.packAuthor.trim(),
      description: this.packDescription.trim(),
      includeConfig: this.includeConfig,
      includeResourcePacks: this.includeResourcePacks,
      includeShaderPacks: this.includeShaderPacks,
      includeSaves: this.includeSaves
    };
    const result = await this.store.exportModpackArchive(this.instance, options, hostContext);
    this.busy = false;
    if (result.ok) {
      this.onClose();
    } else {
      this.errorText = result.error !== undefined ? result.error.message : '导出整合包失败';
    }
  }

  @Builder
  FieldLabel(text: string) {
    Text(text)
      .fontSize(11)
      .fontColor(this.store.theme.textSecondary)
  }

  @Builder
  FormatChoice(value: string, label: string) {
    Button(label)
      .height(34)
      .fontSize(12)
      .fontColor(this.exportFormat === value ? '#FFFFFF' : this.store.theme.textPrimary)
      .backgroundColor(this.exportFormat === value
        ? this.store.theme.primary : this.store.theme.surfaceBg)
      .borderRadius(17)
      .padding({ left: 12, right: 12 })
      .onClick(() => {
        this.exportFormat = value;
      })
  }

  @Builder
  IncludeToggle(label: string, checked: boolean, onToggle: () => void) {
    Row({ space: 4 }) {
      Toggle({ type: ToggleType.Checkbox, isOn: checked })
        .selectedColor(this.store.theme.primary)
        .enabled(!this.busy)
        .onChange((isOn: boolean) => {
          if (isOn !== checked) {
            onToggle();
          }
        })
      Text(label)
        .fontSize(12)
        .fontColor(this.store.theme.textPrimary)
    }
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#99000000')
        .onClick(() => {
          if (!this.busy) {
            this.onClose();
          }
        })
      if (this.instance !== undefined) {
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text('导出整合包')
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
              Text(this.instance.id)
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Button('关闭')
              .height(32)
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(16)
              .enabled(!this.busy)
              .onClick(() => {
                this.onClose();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Scroll() {
            Column({ space: 10 }) {
              Column({ space: 4 }) {
                this.FieldLabel('整合包名称')
                TextInput({ placeholder: '整合包名称', text: this.packName })
                  .height(40)
                  .fontSize(13)
                  .fontColor(this.store.theme.textPrimary)
                  .placeholderColor(this.store.theme.textSecondary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(10)
                  .enabled(!this.busy)
                  .onChange((value: string) => {
                    this.packName = value;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Row({ space: 8 }) {
                Column({ space: 4 }) {
                  this.FieldLabel('版本')
                  TextInput({ placeholder: '1.0.0', text: this.packVersion })
                    .height(40)
                    .fontSize(13)
                    .fontColor(this.store.theme.textPrimary)
                    .placeholderColor(this.store.theme.textSecondary)
                    .backgroundColor(this.store.theme.surfaceBg)
                    .borderRadius(10)
                    .enabled(!this.busy)
                    .onChange((value: string) => {
                      this.packVersion = value;
                    })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)

                Column({ space: 4 }) {
                  this.FieldLabel('作者')
                  TextInput({ placeholder: '作者', text: this.packAuthor })
                    .height(40)
                    .fontSize(13)
                    .fontColor(this.store.theme.textPrimary)
                    .placeholderColor(this.store.theme.textSecondary)
                    .backgroundColor(this.store.theme.surfaceBg)
                    .borderRadius(10)
                    .enabled(!this.busy)
                    .onChange((value: string) => {
                      this.packAuthor = value;
                    })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')

              Column({ space: 4 }) {
                this.FieldLabel('简介（可选）')
                TextInput({ placeholder: '整合包简介', text: this.packDescription })
                  .height(40)
                  .fontSize(13)
                  .fontColor(this.store.theme.textPrimary)
                  .placeholderColor(this.store.theme.textSecondary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(10)
                  .enabled(!this.busy)
                  .onChange((value: string) => {
                    this.packDescription = value;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 5 }) {
                this.FieldLabel('导出格式')
                Row({ space: 8 }) {
                  this.FormatChoice('hmcl', 'HMCL (.zip)')
                  this.FormatChoice('mrpack', 'Modrinth (.mrpack)')
                }
                .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 5 }) {
                this.FieldLabel('可选包含（mods/ 与 options.txt 始终包含）')
                Row({ space: 18 }) {
                  this.IncludeToggle('config', this.includeConfig, () => {
                    this.includeConfig = !this.includeConfig;
                  })
                  this.IncludeToggle('resourcepacks', this.includeResourcePacks, () => {
                    this.includeResourcePacks = !this.includeResourcePacks;
                  })
                }
                .width('100%')

                Row({ space: 18 }) {
                  this.IncludeToggle('shaderpacks', this.includeShaderPacks, () => {
                    this.includeShaderPacks = !this.includeShaderPacks;
                  })
                  this.IncludeToggle('saves', this.includeSaves, () => {
                    this.includeSaves = !this.includeSaves;
                  })
                }
                .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Text('自动排除 logs/、crash-reports/、mobileglues/、last_jvm_output.log；资源将写入 overrides/ 并由所选的 HMCL 或 Modrinth 清单描述。')
                .fontSize(11)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(17)
                .width('100%')
            }
            .width('100%')
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Auto)

          if (this.errorText.length > 0) {
            Text(this.errorText)
              .fontSize(12)
              .fontColor(this.store.theme.danger)
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }

          Row({ space: 8 }) {
            Button('取消')
              .height(40)
              .fontSize(13)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(20)
              .layoutWeight(1)
              .enabled(!this.busy)
              .onClick(() => {
                this.onClose();
              })
            Button(this.busy ? '导出中...' : '导出并保存')
              .height(40)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .backgroundColor(this.store.theme.primary)
              .borderRadius(20)
              .layoutWeight(1)
              .enabled(!this.busy)
              .onClick(() => {
                this.doExport();
              })
          }
          .width('100%')
        }
        .width('92%')
        .height('88%')
        .constraintSize({ maxWidth: 600 })
        .padding(16)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(18)
        .border({ width: 1, color: this.store.theme.borderColor })
      }
    }
    .width('100%')
    .height('100%')
  }
}
