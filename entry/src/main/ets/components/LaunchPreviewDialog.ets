import { common, Want } from '@kit.AbilityKit';
import { LaunchSpec, PathUtils } from 'hmcl_core';
import { BusinessError } from '@kit.BasicServicesKit';
import { NativeRuntimeClient } from 'native_runtime';
import { appChrome } from '../state/AppChrome';
import {
  copyTextToClipboard,
  LauncherStore,
  launcherStore
} from '../state/LauncherStore';

/**
 * Launch preflight dialog: LaunchSpec summary, native validation/dry-run
 * result, JIT diagnostics, warnings and full copyable command line.
 */
@ComponentV2
export struct LaunchPreviewDialog {
  @Param store: LauncherStore = launcherStore;
  @Local copyHint: string = '';

  private quoteArg(arg: string): string {
    if (arg.length === 0) {
      return '""';
    }
    if (arg.indexOf(' ') >= 0 || arg.indexOf('"') >= 0 || arg.indexOf('\n') >= 0) {
      return '"' + arg.split('"').join('\\"') + '"';
    }
    return arg;
  }

  private buildCommandText(): string {
    const spec: LaunchSpec | undefined = this.store.lastLaunchSpec;
    if (spec === undefined) {
      return '';
    }
    const javaBin: string = spec.javaHome.length > 0
      ? PathUtils.join(spec.javaHome, 'bin', 'java')
      : 'java';
    let command: string = this.quoteArg(javaBin);
    for (const jvmArg of spec.jvmArgs) {
      command += ' ' + this.quoteArg(jvmArg);
    }
    command += ' -cp ' + this.quoteArg(spec.classpath.join(':'));
    command += ' ' + spec.mainClass;
    for (const gameArg of spec.gameArgs) {
      command += ' ' + this.quoteArg(gameArg);
    }
    return command;
  }

  private missingResourceWarning(): string {
    const spec: LaunchSpec | undefined = this.store.lastLaunchSpec;
    if (spec === undefined) {
      return '';
    }
    for (const warning of spec.warnings) {
      if (warning.indexOf('个游戏资源文件，请先前往') >= 0) {
        return warning;
      }
    }
    return '';
  }

  private async copyCommand(): Promise<void> {
    const text: string = this.buildCommandText();
    if (text.length === 0) {
      this.store.showBanner('warning', '暂无可复制的命令行');
      return;
    }
    const ok: boolean = await copyTextToClipboard(text);
    this.copyHint = ok ? '已复制完整命令行' : '复制失败，请检查剪贴板权限';
    this.store.showBanner(ok ? 'success' : 'error', this.copyHint);
  }

  private launchGameNow(): void {
    const spec: LaunchSpec | undefined = this.store.lastLaunchSpec;
    if (spec === undefined || spec.javaHome.length === 0) {
      this.store.showBanner('warning', '尚未准备好可用的 OpenJDK，无法启动游戏');
      return;
    }
    if (NativeRuntimeClient.needsProcessRestart()) {
      if (!this.store.savePendingAutoLaunch(spec)) {
        this.store.showBanner('error', '保存自动启动信息失败，请重试');
        return;
      }
      this.store.closeLaunchPreview();
      this.store.showBanner('info', '正在重置 JVM 环境并启动游戏...');
      try {
        const hostContext = this.getUIContext().getHostContext();
        if (hostContext === undefined) {
          this.pushGamePage();
          return;
        }
        const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
        const want: Want = {
          bundleName: 'com.hmcl.harmony',
          abilityName: 'EntryAbility'
        };
        context.getApplicationContext().restartApp(want);
      } catch (error) {
        this.pushGamePage();
      }
      return;
    }
    this.store.closeLaunchPreview();
    this.pushGamePage();
  }

  private pushGamePage(): void {
    try {
      this.getUIContext().getRouter().pushUrl({ url: 'pages/GamePage' }).catch((err: BusinessError) => {
        this.store.showBanner('error', `打开游戏页失败：${err.code} ${err.message}`);
      });
    } catch (error) {
      this.store.showBanner('error', `打开游戏页失败：${String(error)}`);
    }
  }

  @Builder
  InfoRow(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(12)
        .fontColor(this.store.theme.textSecondary)
        .width(86)
      Text(value)
        .fontSize(12)
        .fontColor(this.store.theme.textPrimary)
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  WarningRow(message: string) {
    Row({ space: 8 }) {
      Text('!')
        .fontSize(12)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .width(18)
        .height(18)
        .textAlign(TextAlign.Center)
        .borderRadius(9)
        .backgroundColor(this.store.theme.warning)
      Text(message)
        .fontSize(12)
        .fontColor(this.store.theme.warning)
        .layoutWeight(1)
        .lineHeight(18)
    }
    .width('100%')
    .padding(8)
    .backgroundColor(this.store.theme.surfaceBg)
    .borderRadius(8)
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick(() => {
          this.store.closeLaunchPreview();
        })
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('启动预检')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(this.store.lastLaunchSpec !== undefined
              ? `${this.store.lastLaunchSpec.versionId} · Java ${this.store.lastLaunchSpec.requiredJavaMajor}`
              : 'LaunchSpec / Native Runtime')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Button('关闭')
            .height(32)
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(16)
            .padding({ left: 12, right: 12 })
            .onClick(() => {
              this.store.closeLaunchPreview();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 10 }) {
            if (this.missingResourceWarning().length > 0) {
              Column({ space: 4 }) {
                Text('资源文件不完整')
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFE08A')
                Text(this.missingResourceWarning())
                  .fontSize(13)
                  .fontWeight(FontWeight.Bold)
                  .fontColor('#FFFFFF')
                  .lineHeight(19)
                  .width('100%')
              }
              .width('100%')
              .padding(12)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor('#664A1D00')
              .borderRadius(10)
              .border({ width: 1, color: '#FFB547' })
            }

            if (this.store.lastLaunchError.length > 0) {
              Column({ space: 4 }) {
                Text('预检未通过')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.store.theme.danger)
                Text(this.store.lastLaunchError)
                  .fontSize(12)
                  .fontColor(this.store.theme.danger)
                  .lineHeight(18)
              }
              .width('100%')
              .padding(10)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(10)
            }

            if (this.store.lastLaunchResult !== undefined) {
              Column({ space: 4 }) {
                Text(this.store.lastLaunchResult.launched ? 'Native 校验通过' : 'Native 校验通过（Dry-run）')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.store.theme.success)
                Text(`code: ${this.store.lastLaunchResult.code}`)
                  .fontSize(12)
                  .fontColor(this.store.theme.textPrimary)
                Text(this.store.lastLaunchResult.message)
                  .fontSize(12)
                  .fontColor(this.store.theme.textSecondary)
                  .lineHeight(18)
              }
              .width('100%')
              .padding(10)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(10)
            }

            if (this.store.lastLaunchSpec !== undefined) {
              Column({ space: 5 }) {
                Text('LaunchSpec 摘要')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.store.theme.textPrimary)
                this.InfoRow('游戏目录', this.store.lastLaunchSpec.gameDir)
                this.InfoRow('主类', this.store.lastLaunchSpec.mainClass)
                this.InfoRow('Java', this.store.lastLaunchSpec.javaHome.length > 0
                  ? this.store.lastLaunchSpec.javaHome
                  : `未配置（需 Java ${this.store.lastLaunchSpec.requiredJavaMajor}）`)
                if (this.store.lastLaunchSpec.javaHome.length === 0) {
                  Button(this.store.installingJavaId.length > 0
                    ? '正在自动配置 OpenJDK...'
                    : `一键自动下载并配置 OpenJDK ${this.store.lastLaunchSpec.requiredJavaMajor}`)
                    .width('100%')
                    .height(38)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.store.theme.onPrimary)
                    .backgroundColor(this.store.theme.primary)
                    .borderRadius(12)
                    .margin({ top: 4, bottom: 2 })
                    .enabled(this.store.installingJavaId.length === 0)
                    .onClick(() => {
                      const major: number = this.store.lastLaunchSpec !== undefined
                        ? this.store.lastLaunchSpec.requiredJavaMajor
                        : 17;
                      appChrome.downloadCenterVisible = true;
                      this.store.autoInstallJavaForMajor(major);
                    })
                }
                this.InfoRow('渲染器', this.store.lastLaunchSpec.renderer)
                this.InfoRow('分辨率缩放', `${Math.round(this.store.lastLaunchSpec.resolutionScale * 100)}%`)
                this.InfoRow('Classpath', `${this.store.lastLaunchSpec.classpath.length} 项`)
                this.InfoRow('账号', `${this.store.lastLaunchSpec.accountSummary.username} (${this.store.lastLaunchSpec.accountSummary.accountType})`)
              }
              .width('100%')
              .padding(10)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(10)
            }

            Column({ space: 5 }) {
              Text('设备环境与 JIT 探针')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.store.theme.textPrimary)
              if (this.store.runtimeReport !== undefined) {
                this.InfoRow('ABI / Libc', `${this.store.runtimeReport.abi} / ${this.store.runtimeReport.libcType}`)
                this.InfoRow('JIT 权限', this.store.runtimeReport.jitAllowed
                  ? '已允许可写可执行内存（W→X）'
                  : '受限（需要 ALLOW_WRITABLE_CODE_MEMORY 权限与签名）')
                this.InfoRow('内存 / 页大小', `${this.store.runtimeReport.totalMemoryMb} MB / ${this.store.runtimeReport.pageSizeBytes} B`)
                this.InfoRow('阶段 / 诊断', `${this.store.runtimeReport.phase} · ${this.store.runtimeReport.diagnostics}`)
              } else {
                Text('尚未获取 Native Runtime 探针报告')
                  .fontSize(12)
                  .fontColor(this.store.theme.textSecondary)
              }
            }
            .width('100%')
            .padding(10)
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(10)

            if (this.store.lastLaunchSpec !== undefined) {
              Column({ space: 6 }) {
                Text('告警列表 (warnings)')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.store.theme.textPrimary)
                if (this.store.lastLaunchSpec.warnings.length === 0) {
                  Text('无告警，环境与文件检查通过。')
                    .fontSize(12)
                    .fontColor(this.store.theme.success)
                } else {
                  ForEach(this.store.lastLaunchSpec.warnings, (warning: string, index: number) => {
                    this.WarningRow(warning)
                  }, (warning: string, index: number) => `${index}-${warning}`)
                }
              }
              .width('100%')
              .padding(10)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(10)

              Column({ space: 6 }) {
                Row({ space: 8 }) {
                  Text('完整命令行预览')
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.store.theme.textPrimary)
                    .layoutWeight(1)
                  Button('复制命令行')
                    .height(30)
                    .fontSize(12)
                    .fontColor('#FFFFFF')
                    .backgroundColor(this.store.theme.primary)
                    .borderRadius(15)
                    .padding({ left: 12, right: 12 })
                    .onClick(() => {
                      this.copyCommand();
                    })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                Scroll() {
                  Text(this.buildCommandText())
                    .fontSize(11)
                    .fontColor(this.store.theme.textSecondary)
                    .lineHeight(17)
                    .width('100%')
                }
                .width('100%')
                .height(170)
                .padding(8)
                .backgroundColor(this.store.theme.surfaceBg)
                .borderRadius(8)
                .scrollBar(BarState.Auto)
                if (this.copyHint.length > 0) {
                  Text(this.copyHint)
                    .fontSize(11)
                    .fontColor(this.store.theme.success)
                }
              }
              .width('100%')
              .padding(10)
              .alignItems(HorizontalAlign.Start)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(10)
            }

            Column({ space: 4 }) {
              Text('Phase 2.1 运行说明')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.store.theme.textPrimary)
              Text('Phase 2.1 已接通原生启动链路：「立即启动游戏」会进入全屏 GamePage，在独立 8 MB 栈线程中加载 OpenJDK libjvm.so 并执行 JNI_CreateJavaVM，随后调用版本主类 main()。XComponent 的 OHNativeWindow 与实时 JVM 日志会在该页呈现；若渲染依赖的 LWJGL/EGL 库尚未就绪，异常与退出码会直接显示在日志终端中。')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
                .lineHeight(19)
            }
            .width('100%')
            .padding(10)
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(10)
          }
          .width('100%')
          .padding({ right: 2 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)

        if (this.store.lastLaunchSpec !== undefined && this.store.lastLaunchSpec.javaHome.length > 0) {
          Button('立即启动游戏')
            .width('100%')
            .height(46)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor('#1FAE5B')
            .borderRadius(23)
            .shadow({ radius: 14, color: '#401FAE5B', offsetX: 0, offsetY: 4 })
            .onClick(() => {
              this.launchGameNow();
            })
        }

        Row({ space: 8 }) {
          Button('复制命令行')
            .height(38)
            .fontSize(13)
            .fontColor(this.store.theme.primary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(19)
            .layoutWeight(1)
            .enabled(this.store.lastLaunchSpec !== undefined)
            .onClick(() => {
              this.copyCommand();
            })
          Button('关闭')
            .height(38)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(19)
            .layoutWeight(1)
            .onClick(() => {
              this.store.closeLaunchPreview();
            })
        }
        .width('100%')
      }
      .width('94%')
      .height('86%')
      .constraintSize({ maxWidth: 760 })
      .padding(16)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(18)
      .border({ width: 1, color: this.store.theme.borderColor })
    }
    .width('100%')
    .height('100%')
  }
}
