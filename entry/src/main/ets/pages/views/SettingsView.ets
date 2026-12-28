import { display } from '@kit.ArkUI';
import {
  DownloadSourceType,
  LogEntry,
  LogLevel,
  RendererBackend,
  VersionIsolationMode
} from 'hmcl_core';
import { InfoRow, SectionHeader, SoftBadge } from '../../components/HmclUi';
import {
  copyTextToClipboard,
  LauncherStore,
  launcherStore,
  ThemeOption,
  THEME_OPTIONS
} from '../../state/LauncherStore';
import { HMCL_RADIUS_CARD, HMCL_RADIUS_INNER } from '../../theme/HmclTheme';

@ComponentV2
struct SettingsOptionChip {
  @Param label: string = '';
  @Param selected: boolean = false;
  @Param store: LauncherStore = launcherStore;
  @Event onSelect: () => void = () => {};

  build() {
    Text(this.label)
      .fontSize(12)
      .fontWeight(this.selected ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.selected ? this.store.theme.onPrimary : this.store.theme.textPrimary)
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor(this.selected ? this.store.theme.primary : this.store.theme.surfaceNested)
      .borderRadius(16)
      .maxLines(1)
      .onClick(() => {
        this.onSelect();
      })
  }
}

/**
 * UI 2.0 Launcher Settings page:
 * - Zero overflow on all phone widths (SectionHeader flex layout + clipped equal-width theme cards).
 * - Full dark/light layered surface contrast and clean InfoRow diagnostics.
 */
@ComponentV2
export struct SettingsView {
  @Param store: LauncherStore = launcherStore;

  @Local clientIdDraft: string = '';
  @Local concurrencyDraft: number = 4;
  @Local memoryDraft: number = 2048;
  @Local resolutionDraft: number = 1.0;
  @Local logLevelKey: string = 'DEBUG';
  @Local private licenseExpanded: boolean = false;

  aboutToAppear(): void {
    this.clientIdDraft = this.store.settings.microsoftClientId;
    this.concurrencyDraft = this.store.settings.maxConcurrency;
    this.memoryDraft = this.store.settings.defaultMaxMemoryMb;
    this.resolutionDraft = this.store.settings.defaultResolutionScale;
  }

  private resolutionPercentText(): string {
    return `${Math.round(this.resolutionDraft * 100)}%`;
  }

  private estimatedResolutionText(): string {
    let longSide: number = 2760;
    let shortSide: number = 1256;
    try {
      const currentDisplay = display.getDefaultDisplaySync();
      if (currentDisplay.width > 0 && currentDisplay.height > 0) {
        longSide = Math.max(currentDisplay.width, currentDisplay.height);
        shortSide = Math.min(currentDisplay.width, currentDisplay.height);
      }
    } catch (error) {
    }
    let renderWidth: number = Math.round(longSide * this.resolutionDraft);
    if (renderWidth % 2 !== 0) {
      renderWidth = renderWidth - 1;
    }
    if (renderWidth < 320) {
      renderWidth = 320;
    }
    let renderHeight: number = Math.round(shortSide * this.resolutionDraft);
    if (renderHeight % 2 !== 0) {
      renderHeight = renderHeight - 1;
    }
    if (renderHeight < 240) {
      renderHeight = 240;
    }
    return `${renderWidth}×${renderHeight}`;
  }

  private isResolutionChoice(value: number): boolean {
    return Math.abs(this.resolutionDraft - value) < 0.001;
  }

  private chooseResolutionScale(value: number): void {
    this.resolutionDraft = value;
    this.store.setDefaultResolutionScale(value);
    this.resolutionDraft = this.store.settings.defaultResolutionScale;
  }

  private javaRuntimeSummary(): string {
    if (this.store.javaRuntimes.length === 0) {
      return '未注册';
    }
    const parts: string[] = [];
    for (const runtime of this.store.javaRuntimes) {
      parts.push(`Java ${runtime.majorVersion}`);
    }
    return parts.join(' / ');
  }

  private logRank(level: LogLevel): number {
    if (level === LogLevel.DEBUG) {
      return 0;
    }
    if (level === LogLevel.INFO) {
      return 1;
    }
    if (level === LogLevel.WARN) {
      return 2;
    }
    return 3;
  }

  private selectedLogLevel(): LogLevel {
    if (this.logLevelKey === 'INFO') {
      return LogLevel.INFO;
    }
    if (this.logLevelKey === 'WARN') {
      return LogLevel.WARN;
    }
    if (this.logLevelKey === 'ERROR') {
      return LogLevel.ERROR;
    }
    return LogLevel.DEBUG;
  }

  private filteredLogs(): LogEntry[] {
    const minRank: number = this.logRank(this.selectedLogLevel());
    const filtered: LogEntry[] = [];
    for (const entry of this.store.logEntries) {
      if (this.logRank(entry.level) >= minRank) {
        filtered.push(entry);
      }
    }
    const newestFirst: LogEntry[] = [];
    const maxCount: number = 250;
    for (let i: number = filtered.length - 1; i >= 0 && newestFirst.length < maxCount; i--) {
      newestFirst.push(filtered[i]);
    }
    return newestFirst;
  }

  private pad2(value: number): string {
    return value < 10 ? '0' + value.toString() : value.toString();
  }

  private formatLog(entry: LogEntry): string {
    const date: Date = new Date(entry.timestamp);
    const time: string = `${this.pad2(date.getHours())}:${this.pad2(date.getMinutes())}:${this.pad2(date.getSeconds())}`;
    return `${time} [${entry.level}] [${entry.tag}] ${entry.message}`;
  }

  private logColor(entry: LogEntry): string {
    if (entry.level === LogLevel.ERROR) {
      return this.store.theme.danger;
    }
    if (entry.level === LogLevel.WARN) {
      return this.store.theme.warning;
    }
    if (entry.level === LogLevel.DEBUG) {
      return this.store.theme.textSecondary;
    }
    return this.store.theme.textPrimary;
  }

  private async copyLogs(): Promise<void> {
    const text: string = this.store.exportLogs(this.selectedLogLevel());
    if (text.length === 0) {
      this.store.showBanner('warning', '当前筛选条件下没有日志可导出');
      return;
    }
    const ok: boolean = await copyTextToClipboard(text);
    this.store.showBanner(ok ? 'success' : 'error', ok ? '日志已导出到剪贴板' : '复制日志失败');
  }

  private async saveClientId(): Promise<void> {
    await this.store.setMicrosoftClientId(this.clientIdDraft);
  }

  private isLogLevelSelected(key: string): boolean {
    return this.logLevelKey === key;
  }

  @Builder
  SourceButton(source: DownloadSourceType, title: string, desc: string) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(title)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.settings.downloadSource === source
            ? this.store.theme.onPrimary
            : this.store.theme.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.store.settings.downloadSource === source) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(15)
            .fontColor([this.store.theme.onPrimary])
        }
      }
      .width('100%')

      Text(desc)
        .fontSize(11)
        .fontColor(this.store.settings.downloadSource === source
          ? '#DCEBFF'
          : this.store.theme.textSecondary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .layoutWeight(1)
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.store.settings.downloadSource === source
      ? this.store.theme.primary
      : this.store.theme.surfaceNested)
    .borderRadius(HMCL_RADIUS_INNER)
    .clip(true)
    .onClick(() => {
      if (this.store.settings.downloadSource !== source) {
        this.store.setDownloadSource(source);
      }
    })
  }

  @Builder
  ThemeCard(option: ThemeOption) {
    Column({ space: 10 }) {
      Row({ space: 4 }) {
        Row()
          .width(14)
          .height(14)
          .backgroundColor(option.palette.primary)
          .borderRadius(7)
        Row()
          .width(14)
          .height(14)
          .backgroundColor(option.palette.accent)
          .borderRadius(7)
        Row()
          .width(14)
          .height(14)
          .backgroundColor(option.palette.surfaceBg)
          .borderRadius(7)
          .border({ width: 1, color: option.palette.borderColor })
        Blank()
        if (this.store.theme.id === option.id) {
          SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
            .fontSize(16)
            .fontColor([option.palette.primary])
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text(option.name)
        .fontSize(12)
        .fontWeight(this.store.theme.id === option.id ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(option.palette.textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .layoutWeight(1)
    .padding(10)
    .backgroundColor(option.palette.cardBg)
    .borderRadius(HMCL_RADIUS_INNER)
    .border({
      width: this.store.theme.id === option.id ? 2 : 1,
      color: this.store.theme.id === option.id ? option.palette.primary : option.palette.borderColor
    })
    .clip(true)
    .onClick(() => {
      this.store.setTheme(option.id);
    })
  }

  @Builder
  LogFilterChip(key: string, label: string) {
    Text(label)
      .fontSize(11)
      .fontWeight(this.isLogLevelSelected(key) ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.isLogLevelSelected(key) ? this.store.theme.onPrimary : this.store.theme.textPrimary)
      .padding({ left: 11, right: 11, top: 6, bottom: 6 })
      .backgroundColor(this.isLogLevelSelected(key) ? this.store.theme.primary : this.store.theme.surfaceNested)
      .borderRadius(14)
      .onClick(() => {
        this.logLevelKey = key;
      })
  }

  @Builder
  LicenseBullet(text: string) {
    Row({ space: 6 }) {
      Text('•')
        .fontSize(12)
        .fontColor(this.store.theme.primary)
      Text(text)
        .fontSize(12)
        .fontColor(this.store.theme.textSecondary)
        .lineHeight(19)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        // Download source.
        Column({ space: 12 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.arrow_down_circle'),
            title: '下载源',
            subtitle: 'BMCLAPI 为国内高速镜像，官方源直连 Mojang / Fabric。切换后会刷新版本清单缓存。'
          })
          Row({ space: 10 }) {
            this.SourceButton(DownloadSourceType.BMCLAPI, 'BMCLAPI 镜像', 'bmclapi2.bangbang93.com')
            this.SourceButton(DownloadSourceType.OFFICIAL, '官方 Mojang 源', 'piston-meta.mojang.com')
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })

        // Concurrency and default launch settings.
        Column({ space: 12 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.slider_horizontal_2'),
            title: '下载与默认运行参数',
            subtitle: '新安装的游戏版本会继承这里的默认内存、图形渲染器与目录隔离策略。'
          })

          Column({ space: 4 }) {
            Row({ space: 8 }) {
              Text('最大并发线程数')
                .fontSize(13)
                .fontColor(this.store.theme.textSecondary)
                .layoutWeight(1)
              SoftBadge({
                text: `${this.concurrencyDraft} 线程`,
                textColor: this.store.theme.primary,
                bgColor: this.store.theme.primarySoft
              })
            }
            .width('100%')

            Slider({ value: this.concurrencyDraft, min: 1, max: 16, step: 1 })
              .blockColor(this.store.theme.primary)
              .trackColor(this.store.theme.borderColor)
              .selectedColor(this.store.theme.primary)
              .onChange((value: number, mode: SliderChangeMode) => {
                this.concurrencyDraft = Math.round(value);
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.store.setMaxConcurrency(this.concurrencyDraft);
                }
              })
          }
          .width('100%')

          Column({ space: 4 }) {
            Row({ space: 8 }) {
              Text('全局默认最大内存')
                .fontSize(13)
                .fontColor(this.store.theme.textSecondary)
                .layoutWeight(1)
              SoftBadge({
                text: `${this.memoryDraft} MB`,
                textColor: this.store.theme.primary,
                bgColor: this.store.theme.primarySoft
              })
            }
            .width('100%')

            Slider({ value: this.memoryDraft, min: 512, max: 16384, step: 256 })
              .blockColor(this.store.theme.primary)
              .trackColor(this.store.theme.borderColor)
              .selectedColor(this.store.theme.primary)
              .onChange((value: number, mode: SliderChangeMode) => {
                this.memoryDraft = Math.round(value);
                if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                  this.store.setDefaultMemory(this.memoryDraft);
                }
              })
          }
          .width('100%')

          Text('默认图形渲染器')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .width('100%')
          Row({ space: 8 }) {
            SettingsOptionChip({
              label: 'MobileGlues',
              selected: this.store.settings.defaultRenderer === RendererBackend.MOBILE_GLUES,
              store: this.store,
              onSelect: () => {
                this.store.setDefaultRenderer(RendererBackend.MOBILE_GLUES);
              }
            })
            SettingsOptionChip({
              label: 'GL4ES',
              selected: this.store.settings.defaultRenderer === RendererBackend.GL4ES,
              store: this.store,
              onSelect: () => {
                this.store.setDefaultRenderer(RendererBackend.GL4ES);
              }
            })
            SettingsOptionChip({
              label: 'Zink',
              selected: this.store.settings.defaultRenderer === RendererBackend.ZINK_VULKAN,
              store: this.store,
              onSelect: () => {
                this.store.setDefaultRenderer(RendererBackend.ZINK_VULKAN);
              }
            })
          }
          .width('100%')

          Text('默认版本隔离模式')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .width('100%')
          Row({ space: 8 }) {
            SettingsOptionChip({
              label: '版本隔离',
              selected: this.store.settings.defaultIsolationMode === VersionIsolationMode.ISOLATED,
              store: this.store,
              onSelect: () => {
                this.store.setDefaultIsolationMode(VersionIsolationMode.ISOLATED);
              }
            })
            SettingsOptionChip({
              label: '共享 .minecraft',
              selected: this.store.settings.defaultIsolationMode === VersionIsolationMode.SHARED,
              store: this.store,
              onSelect: () => {
                this.store.setDefaultIsolationMode(VersionIsolationMode.SHARED);
              }
            })
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })

        // Game resolution scale (FCL-style).
        Column({ space: 10 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.slider_horizontal_2'),
            title: '游戏分辨率缩放',
            subtitle: '降低内部渲染分辨率后由硬件合成器全屏拉伸：越低越流畅，越高越清晰'
          })
          Row({ space: 10 }) {
            Text('当前档位')
              .fontSize(13)
              .fontColor(this.store.theme.textSecondary)
            Text(this.resolutionPercentText())
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.primary)
            Blank()
            SoftBadge({
              text: `估算 ${this.estimatedResolutionText()}`,
              textColor: this.store.theme.primary,
              bgColor: this.store.theme.primarySoft
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Slider({ value: this.resolutionDraft, min: 0.35, max: 1.0, step: 0.05 })
            .blockColor(this.store.theme.primary)
            .trackColor(this.store.theme.borderColor)
            .selectedColor(this.store.theme.primary)
            .onChange((value: number, mode: SliderChangeMode) => {
              this.resolutionDraft = Math.round(value * 100) / 100;
              if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
                this.store.setDefaultResolutionScale(this.resolutionDraft);
                this.resolutionDraft = this.store.settings.defaultResolutionScale;
              }
            })
          Scroll() {
            Row({ space: 8 }) {
              SettingsOptionChip({
                label: '50% 极致流畅',
                selected: this.isResolutionChoice(0.50),
                store: this.store,
                onSelect: () => {
                  this.chooseResolutionScale(0.50);
                }
              })
              SettingsOptionChip({
                label: '65% 省电',
                selected: this.isResolutionChoice(0.65),
                store: this.store,
                onSelect: () => {
                  this.chooseResolutionScale(0.65);
                }
              })
              SettingsOptionChip({
                label: '75% 均衡推荐',
                selected: this.isResolutionChoice(0.75),
                store: this.store,
                onSelect: () => {
                  this.chooseResolutionScale(0.75);
                }
              })
              SettingsOptionChip({
                label: '85% 高清',
                selected: this.isResolutionChoice(0.85),
                store: this.store,
                onSelect: () => {
                  this.chooseResolutionScale(0.85);
                }
              })
              SettingsOptionChip({
                label: '100% 原生',
                selected: this.isResolutionChoice(1.0),
                store: this.store,
                onSelect: () => {
                  this.chooseResolutionScale(1.0);
                }
              })
            }
            .padding({ right: 4 })
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')

          Text('新启动的版本若未单独指定会使用此默认值；游戏内顶部“缩放”按钮可实时切换 100% / 85% / 75% / 60% / 50%。')
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(16)
            .width('100%')
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })

        // Microsoft ClientId.
        Column({ space: 10 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.person_crop_circle_fill'),
            title: 'Microsoft Azure ClientId',
            subtitle: '在 Azure 门户注册支持个人账户与公共客户端流的应用后，填入 Application (client) ID。'
          })
          Row({ space: 8 }) {
            TextInput({ placeholder: 'Azure Application (client) ID', text: this.clientIdDraft })
              .height(42)
              .fontSize(12)
              .fontColor(this.store.theme.textPrimary)
              .placeholderColor(this.store.theme.textTertiary)
              .backgroundColor(this.store.theme.surfaceNested)
              .borderRadius(12)
              .layoutWeight(1)
              .onChange((value: string) => {
                this.clientIdDraft = value;
              })
            Button('保存')
              .height(42)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.store.theme.onPrimary)
              .backgroundColor(this.store.theme.primary)
              .borderRadius(12)
              .padding({ left: 16, right: 16 })
              .flexShrink(0)
              .onClick(() => {
                this.saveClientId();
              })
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })

        // Themes (equal width + clipped, zero badge overflow).
        Column({ space: 12 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.paintpalette'),
            title: '界面主题',
            subtitle: '三套 HMCL 风格主题，沉浸式状态栏会自动同步深浅色。'
          })
          Row({ space: 8 }) {
            ForEach(THEME_OPTIONS, (option: ThemeOption) => {
              this.ThemeCard(option)
            }, (option: ThemeOption) => `${option.id}-${this.store.theme.id === option.id}`)
          }
          .width('100%')
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })

        // Native Runtime report (SectionHeader guarantees Refresh button never clips).
        Column({ space: 10 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.bolt_fill'),
            title: 'Native Runtime 设备探针',
            subtitle: '设备 ABI / 内存 / JIT 权限实机诊断',
            actionText: this.store.probeRefreshing ? '探测中' : '刷新',
            actionIcon: $r('sys.symbol.arrow_clockwise'),
            actionEnabled: !this.store.probeRefreshing,
            onAction: () => {
              this.store.refreshProbe();
            }
          })

          if (this.store.runtimeReport !== undefined) {
            Row({ space: 8 }) {
              SoftBadge({
                text: this.store.runtimeReport.jitAllowed ? 'JIT 可写可执行：已允许' : 'JIT 可写可执行：受限',
                textColor: this.store.runtimeReport.jitAllowed
                  ? this.store.theme.success
                  : this.store.theme.warning,
                bgColor: this.store.runtimeReport.jitAllowed
                  ? this.store.theme.successSoft
                  : this.store.theme.warningSoft,
                fontSizeValue: 12
              })
            }
            .width('100%')

            Column() {
              InfoRow({ store: this.store, label: 'CPU 架构', value: this.store.runtimeReport.abi })
              Divider().color(this.store.theme.divider)
              InfoRow({ store: this.store, label: 'C 运行库', value: this.store.runtimeReport.libcType })
              Divider().color(this.store.theme.divider)
              InfoRow({ store: this.store, label: '物理内存', value: `${this.store.runtimeReport.totalMemoryMb} MB` })
              Divider().color(this.store.theme.divider)
              InfoRow({ store: this.store, label: '内存页大小', value: `${this.store.runtimeReport.pageSizeBytes} Bytes` })
              Divider().color(this.store.theme.divider)
              InfoRow({ store: this.store, label: '运行阶段', value: this.store.runtimeReport.phase })
              Divider().color(this.store.theme.divider)
              InfoRow({
                store: this.store,
                label: '已注册 JDK',
                value: `${this.store.javaRuntimes.length} 个 · ${this.javaRuntimeSummary()}`
              })
              Divider().color(this.store.theme.divider)
              InfoRow({
                store: this.store,
                label: '诊断详情',
                value: this.store.runtimeReport.diagnostics,
                maxValueLines: 3
              })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            .backgroundColor(this.store.theme.surfaceNested)
            .borderRadius(HMCL_RADIUS_INNER)
          } else {
            Text('尚无 Native Runtime 探针报告，点击右上角“刷新”重试。')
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

        // Live logs.
        Column({ space: 10 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.doc_plaintext'),
            title: '实时启动器日志',
            subtitle: `缓冲 ${this.store.logEntries.length} 条 · 显示最近 ${this.filteredLogs().length} 条`,
            actionText: '复制',
            actionPrimary: true,
            onAction: () => {
              this.copyLogs();
            }
          })

          Row({ space: 6 }) {
            this.LogFilterChip('DEBUG', '全部')
            this.LogFilterChip('INFO', 'INFO+')
            this.LogFilterChip('WARN', 'WARN+')
            this.LogFilterChip('ERROR', 'ERROR')
            Blank()
            Button('刷新')
              .height(28)
              .fontSize(11)
              .fontColor(this.store.theme.primary)
              .backgroundColor(this.store.theme.primarySoft)
              .borderRadius(14)
              .padding({ left: 10, right: 10 })
              .onClick(() => {
                this.store.refreshLogs();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.filteredLogs().length === 0) {
            Text('暂无匹配日志。')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .padding(12)
              .width('100%')
          } else {
            Scroll() {
              Column({ space: 4 }) {
                ForEach(this.filteredLogs(), (entry: LogEntry, index: number) => {
                  Text(this.formatLog(entry))
                    .fontSize(11)
                    .fontColor(this.logColor(entry))
                    .lineHeight(16)
                    .width('100%')
                }, (entry: LogEntry, index: number) => `${entry.timestamp}-${index}-${entry.tag}`)
              }
              .width('100%')
            }
            .width('100%')
            .height(260)
            .padding(12)
            .backgroundColor(this.store.theme.surfaceNested)
            .borderRadius(HMCL_RADIUS_INNER)
            .scrollBar(BarState.Auto)
          }
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })

        // About launcher.
        Column({ space: 12 }) {
          SectionHeader({
            store: this.store,
            icon: $r('sys.symbol.info_circle_fill'),
            title: '关于启动器',
            subtitle: '版本信息、开源协议、致谢与免责声明'
          })

          Row({ space: 12 }) {
            Image($r('app.media.startIcon'))
              .width(48)
              .height(48)
              .borderRadius(12)
              .objectFit(ImageFit.Cover)
              .flexShrink(0)
            Column({ space: 4 }) {
              Text('Hello!Harmony MCL')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .lineHeight(23)
                .width('100%')
              Text('Hello!Harmony Minecraft Launcher')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(17)
                .width('100%')
              Row({ space: 6 }) {
                SoftBadge({
                  text: 'v1.0.0',
                  textColor: this.store.theme.primary,
                  bgColor: this.store.theme.primarySoft
                })
                SoftBadge({
                  text: 'GPL-3.0',
                  textColor: this.store.theme.success,
                  bgColor: this.store.theme.successSoft
                })
              }
              .width('100%')
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Column() {
            InfoRow({
              store: this.store,
              label: '软件名称',
              value: 'Hello!Harmony Minecraft Launcher (HHMCL)',
              maxValueLines: 5
            })
            Divider().color(this.store.theme.divider)
            InfoRow({
              store: this.store,
              label: '当前版本',
              value: '1.0.0 (HarmonyOS 7 · API 26)',
              maxValueLines: 5
            })
            Divider().color(this.store.theme.divider)
            InfoRow({
              store: this.store,
              label: '开源协议',
              value: 'GNU General Public License v3.0 (GPL-3.0)',
              maxValueLines: 5
            })
            Divider().color(this.store.theme.divider)
            InfoRow({
              store: this.store,
              label: '核心技术',
              value: 'OpenJDK 25 · MobileGlues / Vulkan · OHAudio · 华为超帧',
              maxValueLines: 5
            })
            Divider().color(this.store.theme.divider)
            InfoRow({
              store: this.store,
              label: '支持特性',
              value: 'Vanilla / Fabric / Forge / NeoForge · 整合包导入导出',
              maxValueLines: 5
            })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 4, bottom: 4 })
          .backgroundColor(this.store.theme.surfaceNested)
          .borderRadius(HMCL_RADIUS_INNER)

          Column({ space: 10 }) {
            Column({ space: 3 }) {
              Text('开源声明')
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .width('100%')
              Text('本软件以 GNU General Public License v3.0（GPL-3.0）协议开源发布。您可自由使用、学习、修改与再分发本软件；任何修改版或衍生作品必须保留原始版权声明，并以相同的 GPL-3.0 协议开源。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(19)
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 3 }) {
              Text('致谢')
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .width('100%')
              Text('感谢 HMCL、Fold Craft Launcher (FCL)、MobileGlues、LWJGL、OpenJDK 等开源项目与社区做出的贡献。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(19)
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)

            Column({ space: 3 }) {
              Text('免责声明')
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .width('100%')
              Text('Minecraft 是 Mojang Synergies AB / Microsoft 的商标。本项目为独立社区开源项目，与 Mojang、Microsoft 及华为官方均无关联。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(19)
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Text(this.licenseExpanded ? '收起协议要点' : '展开 GPL-3.0 协议要点')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.primary)
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ top: 10, bottom: 10 })
            .backgroundColor(this.store.theme.primarySoft)
            .borderRadius(18)
            .onClick(() => {
              this.licenseExpanded = !this.licenseExpanded;
            })

          if (this.licenseExpanded) {
            Column({ space: 8 }) {
              Text('GPL-3.0 四项基本自由')
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .width('100%')
              Column({ space: 4 }) {
                this.LicenseBullet('运行自由：可按任何目的运行本程序。')
                this.LicenseBullet('研究自由：可研究程序工作原理，并可修改源代码。')
                this.LicenseBullet('分发自由：可重新分发本程序的副本。')
                this.LicenseBullet('修改分发自由：可分发修改后的版本。')
              }
              .width('100%')

              Text('Copyleft · 相同协议共享源码')
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .width('100%')
              Text('分发本程序或修改版时，必须提供完整的对应源代码，并继续以 GPL-3.0 授权，不得附加额外限制。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(19)
                .width('100%')

              Text('无担保声明（NO WARRANTY）')
                .fontSize(12)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.textPrimary)
                .width('100%')
              Text('本程序按“现状”提供，不附带任何明示或默示担保，包括适销性和特定用途适用性的担保；使用风险由您自行承担。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(19)
                .width('100%')
            }
            .width('100%')
            .padding(12)
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(this.store.theme.surfaceNested)
            .borderRadius(HMCL_RADIUS_INNER)
          }
        }
        .width('100%')
        .padding(16)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(HMCL_RADIUS_CARD)
        .border({ width: 1, color: this.store.theme.borderColor })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 108 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
  }
}
