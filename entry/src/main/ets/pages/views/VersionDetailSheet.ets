import {
  CoreResult,
  GameInstance,
  JavaRuntimeInfo,
  RendererBackend,
  VersionIsolationMode,
  VersionSettings
} from 'hmcl_core';
import { LauncherStore, launcherStore } from '../../state/LauncherStore';
import { ExportModpackDialog } from '../../components/ModpackDialogs';

@ComponentV2
struct VersionChoiceChip {
  @Param label: string = '';
  @Param selected: boolean = false;
  @Param store: LauncherStore = launcherStore;
  @Event onSelect: () => void = () => {};

  build() {
    Text(this.label)
      .fontSize(12)
      .fontColor(this.selected ? '#FFFFFF' : this.store.theme.textPrimary)
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .backgroundColor(this.selected ? this.store.theme.primary : this.store.theme.surfaceBg)
      .borderRadius(15)
      .onClick(() => {
        this.onSelect();
      })
  }
}

/**
 * Per-version settings drawer: isolation, memory sliders, renderer, JDK,
 * resolution scale, extra args, fullscreen and notes.
 */
@ComponentV2
export struct VersionDetailSheet {
  @Param store: LauncherStore = launcherStore;
  @Param instance: GameInstance | undefined = undefined;
  @Event onClose: () => void = () => {
  };
  @Event onSaved: () => void = () => {
  };

  @Local isolationMode: VersionIsolationMode = VersionIsolationMode.ISOLATED;
  @Local minMemoryMb: number = 512;
  @Local maxMemoryMb: number = 2048;
  @Local javaRuntimeId: string = 'auto';
  @Local renderer: RendererBackend = RendererBackend.GL4ES;
  @Local resolutionScale: number = 1.0;
  @Local followGlobalResolution: boolean = true;
  @Local extraJvmText: string = '';
  @Local extraGameText: string = '';
  @Local fullscreen: boolean = false;
  @Local notes: string = '';
  @Local saving: boolean = false;
  @Local exportDialogVisible: boolean = false;

  aboutToAppear(): void {
    if (this.instance === undefined) {
      return;
    }
    const settings: VersionSettings = this.instance.settings;
    this.isolationMode = settings.isolationMode;
    this.minMemoryMb = settings.minMemoryMb;
    this.maxMemoryMb = settings.maxMemoryMb;
    this.javaRuntimeId = settings.javaRuntimeId;
    this.renderer = settings.renderer;
    this.followGlobalResolution = settings.resolutionScale === undefined;
    this.resolutionScale = settings.resolutionScale !== undefined
      ? settings.resolutionScale
      : this.store.settings.defaultResolutionScale;
    this.extraJvmText = settings.extraJvmArgs.join(' ');
    this.extraGameText = settings.extraGameArgs.join(' ');
    this.fullscreen = settings.fullscreen;
    this.notes = settings.notes !== undefined ? settings.notes : '';
  }

  private splitArgs(input: string): string[] {
    const result: string[] = [];
    let current: string = '';
    let quote: string = '';
    let escaped: boolean = false;
    for (let i: number = 0; i < input.length; i++) {
      const ch: string = input.charAt(i);
      if (escaped) {
        current += ch;
        escaped = false;
        continue;
      }
      if (ch === '\\' && quote.length > 0) {
        escaped = true;
        continue;
      }
      if (quote.length > 0) {
        if (ch === quote) {
          quote = '';
        } else {
          current += ch;
        }
        continue;
      }
      if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r') {
        if (current.length > 0) {
          result.push(current);
          current = '';
        }
      } else {
        current += ch;
      }
    }
    if (current.length > 0) {
      result.push(current);
    }
    return result;
  }

  private rendererLabel(value: RendererBackend): string {
    if (value === RendererBackend.MOBILE_GLUES) {
      return 'MobileGlues';
    }
    if (value === RendererBackend.ZINK_VULKAN) {
      return 'Zink';
    }
    return 'GL4ES';
  }

  private runtimeLabel(runtime: JavaRuntimeInfo): string {
    return `${runtime.name} · Java ${runtime.majorVersion} · ${runtime.arch}`;
  }

  private async save(): Promise<void> {
    if (this.instance === undefined || this.saving) {
      return;
    }
    this.saving = true;
    let minMemory: number = Math.round(this.minMemoryMb);
    let maxMemory: number = Math.round(this.maxMemoryMb);
    if (minMemory > maxMemory) {
      const temp: number = minMemory;
      minMemory = maxMemory;
      maxMemory = temp;
    }
    if (minMemory < 128) {
      minMemory = 128;
    }
    const extraJvm: string[] = this.splitArgs(this.extraJvmText);
    const extraGame: string[] = this.splitArgs(this.extraGameText);
    const settings: VersionSettings = {
      versionId: this.instance.id,
      isolationMode: this.isolationMode,
      maxMemoryMb: maxMemory,
      minMemoryMb: minMemory,
      javaRuntimeId: this.javaRuntimeId,
      renderer: this.renderer,
      extraJvmArgs: extraJvm,
      extraGameArgs: extraGame,
      fullscreen: this.fullscreen
    };
    if (this.notes.trim().length > 0) {
      settings.notes = this.notes.trim();
    }
    if (!this.followGlobalResolution) {
      settings.resolutionScale = Math.min(1.0, Math.max(0.35, this.resolutionScale));
    }
    const result: CoreResult<boolean> = await this.store.updateVersionSettings(settings);
    this.saving = false;
    if (result.ok) {
      this.onSaved();
    }
  }

  @Builder
  SectionLabel(text: string) {
    Text(text)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.store.theme.textPrimary)
  }

  @Builder
  SliderRow(label: string, valueText: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.store.theme.textSecondary)
        .width(82)
      Text(valueText)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.store.theme.primary)
        .layoutWeight(1)
        .textAlign(TextAlign.End)
    }
    .width('100%')
  }

  build() {
    Stack() {
      if (this.instance !== undefined) {
        Stack({ alignContent: Alignment.Center }) {
        Row()
          .width('100%')
          .height('100%')
          .backgroundColor('#88000000')
          .onClick(() => {
            this.onClose();
          })
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text('版本设置')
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
            Button('导出整合包')
              .height(30)
              .fontSize(12)
              .fontColor(this.store.theme.primary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(15)
              .padding({ left: 10, right: 10 })
              .onClick(() => {
                this.exportDialogVisible = true;
              })
            Button('关闭')
              .height(30)
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(15)
              .onClick(() => {
                this.onClose();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Scroll() {
            Column({ space: 12 }) {
              Column({ space: 6 }) {
                this.SectionLabel('版本隔离模式')
                Row({ space: 8 }) {
                  VersionChoiceChip({
                    label: '版本隔离',
                    selected: this.isolationMode === VersionIsolationMode.ISOLATED,
                    store: this.store,
                    onSelect: () => {
                      this.isolationMode = VersionIsolationMode.ISOLATED;
                    }
                  })
                  VersionChoiceChip({
                    label: '共享 .minecraft',
                    selected: this.isolationMode === VersionIsolationMode.SHARED,
                    store: this.store,
                    onSelect: () => {
                      this.isolationMode = VersionIsolationMode.SHARED;
                    }
                  })
                }
                .width('100%')
                Text(this.isolationMode === VersionIsolationMode.ISOLATED
                  ? '游戏目录与 mods 位于 versions/<版本>/，各版本互不影响。'
                  : '游戏目录与 mods 共用 .minecraft/ 根目录。')
                  .fontSize(11)
                  .fontColor(this.store.theme.textSecondary)
                  .lineHeight(16)
                  .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 4 }) {
                this.SectionLabel('内存分配')
                this.SliderRow('最小内存', `${this.minMemoryMb} MB`)
                Slider({ value: this.minMemoryMb, min: 128, max: 4096, step: 128 })
                  .blockColor(this.store.theme.primary)
                  .trackColor(this.store.theme.borderColor)
                  .selectedColor(this.store.theme.primary)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    this.minMemoryMb = Math.round(value);
                  })
                this.SliderRow('最大内存', `${this.maxMemoryMb} MB`)
                Slider({ value: this.maxMemoryMb, min: 512, max: 16384, step: 256 })
                  .blockColor(this.store.theme.primary)
                  .trackColor(this.store.theme.borderColor)
                  .selectedColor(this.store.theme.primary)
                  .onChange((value: number, mode: SliderChangeMode) => {
                    this.maxMemoryMb = Math.round(value);
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 6 }) {
                this.SectionLabel('渲染器')
                Row({ space: 8 }) {
                  VersionChoiceChip({
                    label: 'MobileGlues',
                    selected: this.renderer === RendererBackend.MOBILE_GLUES,
                    store: this.store,
                    onSelect: () => {
                      this.renderer = RendererBackend.MOBILE_GLUES;
                    }
                  })
                  VersionChoiceChip({
                    label: 'GL4ES',
                    selected: this.renderer === RendererBackend.GL4ES,
                    store: this.store,
                    onSelect: () => {
                      this.renderer = RendererBackend.GL4ES;
                    }
                  })
                  VersionChoiceChip({
                    label: 'Zink',
                    selected: this.renderer === RendererBackend.ZINK_VULKAN,
                    store: this.store,
                    onSelect: () => {
                      this.renderer = RendererBackend.ZINK_VULKAN;
                    }
                  })
                }
                .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 6 }) {
                this.SectionLabel('Java 运行时 (JDK)')
                Scroll() {
                  Row({ space: 8 }) {
                    VersionChoiceChip({
                      label: '自动选择',
                      selected: this.javaRuntimeId === 'auto',
                      store: this.store,
                      onSelect: () => {
                        this.javaRuntimeId = 'auto';
                      }
                    })
                    ForEach(this.store.javaRuntimes, (runtime: JavaRuntimeInfo) => {
                      VersionChoiceChip({
                        label: this.runtimeLabel(runtime),
                        selected: this.javaRuntimeId === runtime.id,
                        store: this.store,
                        onSelect: () => {
                          this.javaRuntimeId = runtime.id;
                        }
                      })
                    }, (runtime: JavaRuntimeInfo) => runtime.id)
                  }
                  .padding({ right: 4 })
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
                .width('100%')
                if (this.store.javaRuntimes.length === 0) {
                  Text('尚未注册 OHOS OpenJDK，将自动匹配或提示缺失 JDK。可在设置 / 下载页的运行环境处注册。')
                    .fontSize(11)
                    .fontColor(this.store.theme.textSecondary)
                    .lineHeight(16)
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 6 }) {
                this.SectionLabel('分辨率缩放')
                Text(this.followGlobalResolution
                  ? `跟随全局：${Math.round(this.store.settings.defaultResolutionScale * 100)}%`
                  : `仅此版本：${Math.round(this.resolutionScale * 100)}%`)
                  .fontSize(11)
                  .fontColor(this.store.theme.textSecondary)
                Scroll() {
                  Row({ space: 8 }) {
                    VersionChoiceChip({
                      label: '跟随全局',
                      selected: this.followGlobalResolution,
                      store: this.store,
                      onSelect: () => {
                        this.followGlobalResolution = true;
                      }
                    })
                    VersionChoiceChip({
                      label: '50%',
                      selected: !this.followGlobalResolution &&
                        Math.abs(this.resolutionScale - 0.50) < 0.001,
                      store: this.store,
                      onSelect: () => {
                        this.followGlobalResolution = false;
                        this.resolutionScale = 0.50;
                      }
                    })
                    VersionChoiceChip({
                      label: '75%',
                      selected: !this.followGlobalResolution &&
                        Math.abs(this.resolutionScale - 0.75) < 0.001,
                      store: this.store,
                      onSelect: () => {
                        this.followGlobalResolution = false;
                        this.resolutionScale = 0.75;
                      }
                    })
                    VersionChoiceChip({
                      label: '85%',
                      selected: !this.followGlobalResolution &&
                        Math.abs(this.resolutionScale - 0.85) < 0.001,
                      store: this.store,
                      onSelect: () => {
                        this.followGlobalResolution = false;
                        this.resolutionScale = 0.85;
                      }
                    })
                    VersionChoiceChip({
                      label: '100%',
                      selected: !this.followGlobalResolution &&
                        Math.abs(this.resolutionScale - 1.0) < 0.001,
                      store: this.store,
                      onSelect: () => {
                        this.followGlobalResolution = false;
                        this.resolutionScale = 1.0;
                      }
                    })
                  }
                  .padding({ right: 4 })
                }
                .scrollable(ScrollDirection.Horizontal)
                .scrollBar(BarState.Off)
                .width('100%')
                Text('更多百分比档位与全局默认值在「设置 → 游戏分辨率缩放」中调整。')
                  .fontSize(11)
                  .fontColor(this.store.theme.textTertiary)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Row({ space: 8 }) {
                this.SectionLabel('全屏启动')
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.fullscreen })
                  .selectedColor(this.store.theme.primary)
                  .onChange((isOn: boolean) => {
                    this.fullscreen = isOn;
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

              Column({ space: 5 }) {
                this.SectionLabel('额外 JVM 参数')
                TextInput({ placeholder: '-XX:+UseG1GC -Dfoo=bar', text: this.extraJvmText })
                  .height(42)
                  .fontSize(13)
                  .fontColor(this.store.theme.textPrimary)
                  .placeholderColor(this.store.theme.textSecondary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(10)
                  .onChange((value: string) => {
                    this.extraJvmText = value;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 5 }) {
                this.SectionLabel('额外游戏参数')
                TextInput({ placeholder: '--demo --quickPlayPath ...', text: this.extraGameText })
                  .height(42)
                  .fontSize(13)
                  .fontColor(this.store.theme.textPrimary)
                  .placeholderColor(this.store.theme.textSecondary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(10)
                  .onChange((value: string) => {
                    this.extraGameText = value;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)

              Column({ space: 5 }) {
                this.SectionLabel('备注')
                TextInput({ placeholder: '可选：给这个版本写一点备注', text: this.notes })
                  .height(42)
                  .fontSize(13)
                  .fontColor(this.store.theme.textPrimary)
                  .placeholderColor(this.store.theme.textSecondary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(10)
                  .onChange((value: string) => {
                    this.notes = value;
                  })
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding({ right: 4 })
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Auto)

          Row({ space: 8 }) {
            Button('取消')
              .height(40)
              .fontSize(13)
              .fontColor(this.store.theme.textSecondary)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(20)
              .layoutWeight(1)
              .onClick(() => {
                this.onClose();
              })
            Button(this.saving ? '保存中...' : '保存设置')
              .height(40)
              .fontSize(13)
              .fontColor('#FFFFFF')
              .backgroundColor(this.store.theme.primary)
              .borderRadius(20)
              .layoutWeight(1)
              .enabled(!this.saving)
              .onClick(() => {
                this.save();
              })
          }
          .width('100%')
        }
        .width('94%')
        .height('88%')
        .constraintSize({ maxWidth: 700 })
        .padding(16)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(18)
        .border({ width: 1, color: this.store.theme.borderColor })
        }
        .width('100%')
        .height('100%')
      }

      if (this.exportDialogVisible && this.instance !== undefined) {
        ExportModpackDialog({
          store: this.store,
          instance: this.instance,
          onClose: () => {
            this.exportDialogVisible = false;
          }
        })
      }
    }
    .width('100%')
    .height('100%')
  }
}
