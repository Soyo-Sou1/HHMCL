import { common } from '@kit.AbilityKit';
import {
  CoreResult,
  DownloadSourceType,
  FabricLoaderInfo,
  JavaRuntimeDownloadOption,
  JavaRuntimeInfo,
  MinecraftReleaseType,
  ModpackInspectInfo,
  RemoteModSummary,
  RemoteModVersion,
  VersionSummary
} from 'hmcl_core';
import { EmptyStateView } from '../../components/EmptyStateView';
import { SectionHeader, SoftBadge } from '../../components/HmclUi';
import { ImportModpackDialog } from '../../components/ModpackDialogs';
import { appChrome } from '../../state/AppChrome';
import { formatBytes } from '../../state/DownloadStats';
import {
  LauncherStore,
  ModpackPickResult,
  launcherStore
} from '../../state/LauncherStore';
import { HMCL_RADIUS_CARD, HMCL_RADIUS_INNER } from '../../theme/HmclTheme';

/**
 * Download center with three sub tabs:
 *   0. Vanilla / Fabric game installation
 *   1. Modrinth mod marketplace
 *   2. OHOS OpenJDK runtime environment management
 */
@ComponentV2
export struct DownloadView {
  @Param store: LauncherStore = launcherStore;

  @Local subTab: number = 0;
  @Local filterKey: string = 'release';
  @Local keyword: string = '';
  @Local visibleLimit: number = 40;
  @Local selectedInstallVersion: VersionSummary | undefined = undefined;
  @Local instanceNameDraft: string = '';
  @Local nameManuallyEdited: boolean = false;
  private lastAutoName: string = '';
  @Local installOption: string = 'vanilla';
  @Local installBusy: boolean = false;
  @Local installError: string = '';
  @Local fabricLoaders: FabricLoaderInfo[] = [];
  @Local fabricLoaderVersion: string = '';
  @Local forgeVersions: string[] = [];
  @Local forgeVersion: string = '';
  @Local neoForgeVersions: string[] = [];
  @Local neoForgeVersion: string = '';
  @Local loaderLoading: boolean = false;

  @Local pickingModpack: boolean = false;
  @Local importDialogVisible: boolean = false;
  @Local importInfo: ModpackInspectInfo | undefined = undefined;
  @Local importArchivePath: string = '';

  @Local modrinthKeyword: string = '';
  @Local downloadingVersionId: string = '';

  @Local jdkPath: string = '';
  @Local registeringJdk: boolean = false;

  aboutToAppear(): void {
    this.store.ensureVersionListLoaded();
  }

  private filteredGameVersions(): VersionSummary[] {
    const keywordLower: string = this.keyword.trim().toLowerCase();
    const result: VersionSummary[] = [];
    for (const version of this.store.versionListEntries) {
      let typeMatches: boolean = false;
      if (this.filterKey === 'old') {
        typeMatches = version.type === MinecraftReleaseType.OLD_BETA ||
          version.type === MinecraftReleaseType.OLD_ALPHA;
      } else if (this.filterKey === 'snapshot') {
        typeMatches = version.type === MinecraftReleaseType.SNAPSHOT;
      } else {
        typeMatches = version.type === MinecraftReleaseType.RELEASE;
      }
      if (!typeMatches) {
        continue;
      }
      if (keywordLower.length > 0 && version.id.toLowerCase().indexOf(keywordLower) < 0) {
        continue;
      }
      result.push(version);
    }
    return result;
  }

  private visibleVersions(): VersionSummary[] {
    const all: VersionSummary[] = this.filteredGameVersions();
    if (all.length <= this.visibleLimit) {
      return all;
    }
    return all.slice(0, this.visibleLimit);
  }

  private matchingVersionCount(): number {
    return this.filteredGameVersions().length;
  }

  private shortDate(time: string): string {
    if (time.length >= 10) {
      return time.substring(0, 10);
    }
    return time;
  }

  private typeLabel(type: MinecraftReleaseType): string {
    if (type === MinecraftReleaseType.SNAPSHOT) {
      return '快照';
    }
    if (type === MinecraftReleaseType.OLD_BETA) {
      return 'Old Beta';
    }
    if (type === MinecraftReleaseType.OLD_ALPHA) {
      return 'Old Alpha';
    }
    return '正式版';
  }

  private async switchSource(source: DownloadSourceType): Promise<void> {
    await this.store.setDownloadSource(source);
    await this.store.refreshVersionList();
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

  private setAutoInstanceName(name: string): void {
    this.lastAutoName = name;
    this.instanceNameDraft = name;
  }

  private openInstallMenu(version: VersionSummary): void {
    this.selectedInstallVersion = version;
    this.setAutoInstanceName(version.id);
    this.nameManuallyEdited = false;
    this.installOption = 'vanilla';
    this.fabricLoaders = [];
    this.fabricLoaderVersion = '';
    this.forgeVersions = [];
    this.forgeVersion = '';
    this.neoForgeVersions = [];
    this.neoForgeVersion = '';
    this.loaderLoading = false;
    this.installError = '';
  }

  private backToVersionList(): void {
    if (this.installBusy) {
      this.store.showBanner('warning', '安装任务正在进行，请等待或通过下载任务取消');
      return;
    }
    this.selectedInstallVersion = undefined;
    this.installError = '';
    this.loaderLoading = false;
  }

  private defaultInstanceNameForLoader(kind: string, loaderVersion: string): string {
    if (this.selectedInstallVersion === undefined) {
      return '';
    }
    const id: string = this.selectedInstallVersion.id;
    if (kind === 'fabric') {
      return id + '-fabric-' + loaderVersion;
    }
    if (kind === 'forge') {
      return id + '-forge-' + loaderVersion;
    }
    if (kind === 'neoforge') {
      return id + '-neoforge-' + loaderVersion;
    }
    return id;
  }

  private updateDefaultLoaderName(): void {
    if (this.nameManuallyEdited || this.selectedInstallVersion === undefined) {
      return;
    }
    if (this.installOption === 'fabric' && this.fabricLoaderVersion.length > 0) {
      this.setAutoInstanceName(this.defaultInstanceNameForLoader('fabric', this.fabricLoaderVersion));
    } else if (this.installOption === 'forge' && this.forgeVersion.length > 0) {
      this.setAutoInstanceName(this.defaultInstanceNameForLoader('forge', this.forgeVersion));
    } else if (this.installOption === 'neoforge' && this.neoForgeVersion.length > 0) {
      this.setAutoInstanceName(this.defaultInstanceNameForLoader('neoforge', this.neoForgeVersion));
    }
  }

  private async selectInstallOption(option: string): Promise<void> {
    if (this.installBusy) {
      return;
    }
    if (this.selectedInstallVersion === undefined) {
      return;
    }
    if (this.loaderLoading && option !== this.installOption) {
      this.installError = '正在获取版本列表，请稍候...';
      return;
    }
    this.installOption = option;
    this.installError = '';
    if (option === 'vanilla') {
      if (!this.nameManuallyEdited) {
        this.setAutoInstanceName(this.selectedInstallVersion.id);
      }
      return;
    }
    if (!this.nameManuallyEdited) {
      this.setAutoInstanceName(this.selectedInstallVersion.id + '-' + option);
    }
    if (option === 'fabric' && this.fabricLoaders.length === 0) {
      await this.loadLoaderVersions('fabric');
    } else if (option === 'forge' && this.forgeVersions.length === 0) {
      await this.loadLoaderVersions('forge');
    } else if (option === 'neoforge' && this.neoForgeVersions.length === 0) {
      await this.loadLoaderVersions('neoforge');
    } else {
      this.updateDefaultLoaderName();
    }
  }

  private async loadLoaderVersions(kind: string): Promise<void> {
    const target: VersionSummary | undefined = this.selectedInstallVersion;
    if (target === undefined || this.loaderLoading) {
      return;
    }
    this.loaderLoading = true;
    this.installError = '';
    try {
      if (kind === 'fabric') {
        const result: CoreResult<FabricLoaderInfo[]> =
          await this.store.loadFabricLoaders(target.id);
        if (this.selectedInstallVersion === undefined ||
          this.selectedInstallVersion.id !== target.id || this.installOption !== kind) {
          return;
        }
        if (result.ok && result.data !== undefined) {
          this.fabricLoaders = result.data;
          let chosen: string = '';
          for (const info of result.data) {
            if (info.stable) {
              chosen = info.version;
              break;
            }
          }
          if (chosen.length === 0 && result.data.length > 0) {
            chosen = result.data[0].version;
          }
          this.fabricLoaderVersion = chosen;
          if (chosen.length === 0) {
            this.installError = `没有找到适配 Minecraft ${target.id} 的 Fabric Loader`;
          } else {
            this.updateDefaultLoaderName();
          }
        } else {
          this.installError = `获取 Fabric Loader 列表失败: ${result.error !== undefined ? result.error.message : '未知错误'}`;
        }
      } else if (kind === 'forge') {
        const result: CoreResult<string[]> = await this.store.loadForgeVersions(target.id);
        if (this.selectedInstallVersion === undefined ||
          this.selectedInstallVersion.id !== target.id || this.installOption !== kind) {
          return;
        }
        if (result.ok && result.data !== undefined) {
          this.forgeVersions = result.data;
          this.forgeVersion = result.data.length > 0 ? result.data[0] : '';
          if (result.data.length === 0) {
            this.installError = `没有找到适配 Minecraft ${target.id} 的 Forge 版本`;
          } else {
            this.updateDefaultLoaderName();
          }
        } else {
          this.installError = `获取 Forge 版本列表失败: ${result.error !== undefined ? result.error.message : '未知错误'}`;
        }
      } else if (kind === 'neoforge') {
        const result: CoreResult<string[]> = await this.store.loadNeoForgeVersions(target.id);
        if (this.selectedInstallVersion === undefined ||
          this.selectedInstallVersion.id !== target.id || this.installOption !== kind) {
          return;
        }
        if (result.ok && result.data !== undefined) {
          this.neoForgeVersions = result.data;
          this.neoForgeVersion = result.data.length > 0 ? result.data[0] : '';
          if (result.data.length === 0) {
            this.installError = `没有找到适配 Minecraft ${target.id} 的 NeoForge 版本`;
          } else {
            this.updateDefaultLoaderName();
          }
        } else {
          this.installError = `获取 NeoForge 版本列表失败: ${result.error !== undefined ? result.error.message : '未知错误'}`;
        }
      }
    } finally {
      this.loaderLoading = false;
    }
  }

  private async startInstall(): Promise<void> {
    const target: VersionSummary | undefined = this.selectedInstallVersion;
    if (target === undefined || this.installBusy) {
      return;
    }
    const instanceName: string = this.instanceNameDraft.trim();
    if (instanceName.length === 0) {
      this.installError = '请输入实例名称';
      return;
    }
    if (this.installOption === 'fabric' && this.fabricLoaderVersion.length === 0) {
      this.installError = '请选择 Fabric Loader 版本';
      return;
    }
    if (this.installOption === 'forge' && this.forgeVersion.length === 0) {
      this.installError = '请选择 Forge 版本';
      return;
    }
    if (this.installOption === 'neoforge' && this.neoForgeVersion.length === 0) {
      this.installError = '请选择 NeoForge 版本';
      return;
    }
    this.installBusy = true;
    this.installError = '';
    let success: boolean = false;
    let failureMessage: string = '';
    if (this.installOption === 'vanilla') {
      const result = await this.store.installVanillaVersionNamed(target, instanceName);
      success = result.ok;
      failureMessage = result.error !== undefined ? result.error.message : '安装原版失败';
    } else if (this.installOption === 'fabric') {
      const result = await this.store.installFabricVersion(
        target.id, this.fabricLoaderVersion, instanceName);
      success = result.ok;
      failureMessage = result.error !== undefined ? result.error.message : '安装 Fabric 失败';
    } else if (this.installOption === 'forge') {
      const result = await this.store.installForgeVersion(
        target.id, this.forgeVersion, instanceName);
      success = result.ok;
      failureMessage = result.error !== undefined ? result.error.message : '安装 Forge 失败';
    } else if (this.installOption === 'neoforge') {
      const result = await this.store.installNeoForgeVersion(
        target.id, this.neoForgeVersion, instanceName);
      success = result.ok;
      failureMessage = result.error !== undefined ? result.error.message : '安装 NeoForge 失败';
    }
    this.installBusy = false;
    if (success) {
      this.selectedInstallVersion = undefined;
      this.installError = '';
      this.nameManuallyEdited = false;
      return;
    }
    this.installError = failureMessage;
  }

  private async searchModrinth(): Promise<void> {
    await this.store.searchModrinth(this.modrinthKeyword);
  }

  private async openProjectVersions(projectId: string): Promise<void> {
    await this.store.loadModrinthVersions(projectId);
  }

  private async downloadModVersion(version: RemoteModVersion): Promise<void> {
    if (this.downloadingVersionId.length > 0) {
      this.store.showBanner('warning', '已有 Mod 正在下载，请等待完成');
      return;
    }
    this.downloadingVersionId = version.versionId;
    await this.store.downloadModrinthVersion(version);
    this.downloadingVersionId = '';
  }

  private async registerJdk(): Promise<void> {
    if (this.registeringJdk) {
      return;
    }
    if (this.jdkPath.trim().length === 0) {
      this.store.showBanner('warning', '请输入 OHOS OpenJDK 根目录路径');
      return;
    }
    this.registeringJdk = true;
    const result: CoreResult<JavaRuntimeInfo> =
      await this.store.registerJavaRuntime(this.jdkPath.trim());
    this.registeringJdk = false;
    if (result.ok) {
      this.jdkPath = '';
    }
  }

  private modFileSummary(version: RemoteModVersion): string {
    for (const file of version.files) {
      if (file.primary) {
        return file.fileName;
      }
    }
    if (version.files.length > 0) {
      return version.files[0].fileName;
    }
    return '无可用文件';
  }

  @Builder
  SubTabButton(index: number, label: string) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.subTab === index ? FontWeight.Bold : FontWeight.Regular)
      .fontColor(this.subTab === index ? '#FFFFFF' : this.store.theme.textPrimary)
      .textAlign(TextAlign.Center)
      .padding({ top: 9, bottom: 9 })
      .layoutWeight(1)
      .backgroundColor(this.subTab === index ? this.store.theme.primary : this.store.theme.cardBg)
      .borderRadius(12)
      .onClick(() => {
        this.subTab = index;
      })
  }

  @Builder
  FilterChip(key: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontColor(this.filterKey === key ? '#FFFFFF' : this.store.theme.textPrimary)
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .backgroundColor(this.filterKey === key ? this.store.theme.primary : this.store.theme.cardBg)
      .borderRadius(15)
      .onClick(() => {
        this.filterKey = key;
        this.visibleLimit = 40;
      })
  }

  @Builder
  SourceChip(source: DownloadSourceType, label: string) {
    Text(label)
      .fontSize(12)
      .fontColor(this.store.settings.downloadSource === source ? '#FFFFFF' : this.store.theme.textPrimary)
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .backgroundColor(this.store.settings.downloadSource === source
        ? this.store.theme.primary : this.store.theme.surfaceBg)
      .borderRadius(15)
      .onClick(() => {
        if (this.store.settings.downloadSource !== source) {
          this.switchSource(source);
        }
      })
  }

  private installButtonLabel(): string {
    if (this.installBusy) {
      return '安装中...';
    }
    if (this.installOption === 'fabric') {
      return this.fabricLoaderVersion.length > 0
        ? `安装 Fabric ${this.fabricLoaderVersion}` : '安装 Fabric';
    }
    if (this.installOption === 'forge') {
      return this.forgeVersion.length > 0
        ? `安装 Forge ${this.forgeVersion}` : '安装 Forge';
    }
    if (this.installOption === 'neoforge') {
      return this.neoForgeVersion.length > 0
        ? `安装 NeoForge ${this.neoForgeVersion}` : '安装 NeoForge';
    }
    return '安装原版';
  }

  private canStartInstall(): boolean {
    if (this.installBusy || this.loaderLoading || this.instanceNameDraft.trim().length === 0) {
      return false;
    }
    if (this.installOption === 'fabric') {
      return this.fabricLoaderVersion.length > 0;
    }
    if (this.installOption === 'forge') {
      return this.forgeVersion.length > 0;
    }
    if (this.installOption === 'neoforge') {
      return this.neoForgeVersion.length > 0;
    }
    return true;
  }

  @Builder
  InstallOptionChip(option: string, label: string) {
    Button(label)
      .height(40)
      .fontSize(13)
      .fontWeight(this.installOption === option ? FontWeight.Bold : FontWeight.Medium)
      .fontColor(this.installOption === option ? '#FFFFFF' : this.store.theme.textPrimary)
      .backgroundColor(this.installOption === option
        ? this.store.theme.primary : this.store.theme.surfaceBg)
      .borderRadius(12)
      .border({
        width: 1,
        color: this.installOption === option
          ? this.store.theme.primary : this.store.theme.borderColor
      })
      .layoutWeight(1)
      .enabled(!this.installBusy && !this.loaderLoading)
      .onClick(() => {
        this.selectInstallOption(option);
      })
  }

  @Builder
  InstallMenu(version: VersionSummary) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Button('← 返回版本列表')
          .height(34)
          .fontSize(12)
          .fontColor(this.store.theme.primary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(17)
          .padding({ left: 12, right: 12 })
          .enabled(!this.installBusy)
          .onClick(() => {
            this.backToVersionList();
          })
        Column({ space: 2 }) {
          Text(`安装 Minecraft ${version.id}`)
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.theme.textPrimary)
          Text('选择安装类型并设置实例名称')
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Column({ space: 5 }) {
        Text('实例名称')
          .fontSize(12)
          .fontColor(this.store.theme.textSecondary)
        TextInput({ placeholder: '实例名称', text: this.instanceNameDraft })
          .height(42)
          .fontSize(13)
          .fontColor(this.store.theme.textPrimary)
          .placeholderColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.cardBg)
          .borderRadius(12)
          .enabled(!this.installBusy)
          .onChange((value: string) => {
            this.instanceNameDraft = value;
            if (value !== this.lastAutoName) {
              this.nameManuallyEdited = true;
            }
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Row({ space: 8 }) {
        this.InstallOptionChip('vanilla', '安装原版')
        this.InstallOptionChip('fabric', '安装 Fabric')
      }
      .width('100%')

      Row({ space: 8 }) {
        this.InstallOptionChip('forge', '安装 Forge')
        this.InstallOptionChip('neoforge', '安装 NeoForge')
      }
      .width('100%')

      Column({ space: 8 }) {
        if (this.installOption === 'vanilla') {
          Text('安装原版 Minecraft')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.textPrimary)
          Text(`将安装 Minecraft ${version.id}。如果实例名称不是原版版本号，会在安装原版后克隆出独立的版本目录与客户端 JAR，不覆盖原版实例。`)
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(17)
            .width('100%')
        } else if (this.installOption === 'fabric') {
          Text('选择 Fabric Loader 版本')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.textPrimary)
          if (this.loaderLoading) {
            Row({ space: 8 }) {
              LoadingProgress()
                .width(20)
                .height(20)
                .color(this.store.theme.primary)
              Text('正在获取可用的 Fabric Loader...')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
            }
            .width('100%')
          } else if (this.fabricLoaders.length === 0) {
            Text('没有可用的 Fabric Loader。请再次点击「安装 Fabric」重试。')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .width('100%')
          } else {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.fabricLoaders, (info: FabricLoaderInfo) => {
                  Text(info.version + (info.stable ? ' · 稳定' : ''))
                    .fontSize(12)
                    .fontColor(this.fabricLoaderVersion === info.version
                      ? '#FFFFFF' : this.store.theme.textPrimary)
                    .padding({ left: 10, right: 10, top: 7, bottom: 7 })
                    .backgroundColor(this.fabricLoaderVersion === info.version
                      ? this.store.theme.primary : this.store.theme.cardBg)
                    .borderRadius(14)
                    .onClick(() => {
                      if (this.installBusy) {
                        return;
                      }
                      this.fabricLoaderVersion = info.version;
                      this.updateDefaultLoaderName();
                    })
                }, (info: FabricLoaderInfo) => info.version)
              }
              .padding({ right: 4 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }
          Text('Fabric 安装器会拉取对应 Minecraft 版本的 Loader Profile 并下载全部依赖库。')
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(17)
            .width('100%')
        } else if (this.installOption === 'forge') {
          Text('选择 Forge 版本')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.textPrimary)
          if (this.loaderLoading) {
            Row({ space: 8 }) {
              LoadingProgress()
                .width(20)
                .height(20)
                .color(this.store.theme.primary)
              Text('正在获取可用的 Forge 版本...')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
            }
            .width('100%')
          } else if (this.forgeVersions.length === 0) {
            Text('没有可用的 Forge 版本。请再次点击「安装 Forge」重试。')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .width('100%')
          } else {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.forgeVersions, (loader: string) => {
                  Text(loader)
                    .fontSize(12)
                    .fontColor(this.forgeVersion === loader
                      ? '#FFFFFF' : this.store.theme.textPrimary)
                    .padding({ left: 10, right: 10, top: 7, bottom: 7 })
                    .backgroundColor(this.forgeVersion === loader
                      ? this.store.theme.primary : this.store.theme.cardBg)
                    .borderRadius(14)
                    .onClick(() => {
                      if (this.installBusy) {
                        return;
                      }
                      this.forgeVersion = loader;
                      this.updateDefaultLoaderName();
                    })
                }, (loader: string) => loader)
              }
              .padding({ right: 4 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }
          Text(`需要已经安装原版 Minecraft ${version.id}，否则安装器会提示缺少基础版本。可先返回列表安装原版。`)
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(17)
            .width('100%')
        } else if (this.installOption === 'neoforge') {
          Text('选择 NeoForge 版本')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.textPrimary)
          if (this.loaderLoading) {
            Row({ space: 8 }) {
              LoadingProgress()
                .width(20)
                .height(20)
                .color(this.store.theme.primary)
              Text('正在获取可用的 NeoForge 版本...')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
            }
            .width('100%')
          } else if (this.neoForgeVersions.length === 0) {
            Text('没有可用的 NeoForge 版本。请再次点击「安装 NeoForge」重试。')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
              .width('100%')
          } else {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.neoForgeVersions, (loader: string) => {
                  Text(loader)
                    .fontSize(12)
                    .fontColor(this.neoForgeVersion === loader
                      ? '#FFFFFF' : this.store.theme.textPrimary)
                    .padding({ left: 10, right: 10, top: 7, bottom: 7 })
                    .backgroundColor(this.neoForgeVersion === loader
                      ? this.store.theme.primary : this.store.theme.cardBg)
                    .borderRadius(14)
                    .onClick(() => {
                      if (this.installBusy) {
                        return;
                      }
                      this.neoForgeVersion = loader;
                      this.updateDefaultLoaderName();
                    })
                }, (loader: string) => loader)
              }
              .padding({ right: 4 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }
          Text(`需要已经安装原版 Minecraft ${version.id}，否则安装器会提示缺少基础版本。可先返回列表安装原版。`)
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(17)
            .width('100%')
        }
      }
      .width('100%')
      .padding(12)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor(this.store.theme.surfaceBg)
      .borderRadius(12)

      if (this.installError.length > 0) {
        Text(this.installError)
          .fontSize(12)
          .fontColor(this.store.theme.danger)
          .lineHeight(18)
          .width('100%')
      }

      if (this.installBusy) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(20)
            .height(20)
            .color(this.store.theme.primary)
          Text('安装进行中，进度和取消操作见全局下载任务浮层。')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
        }
        .width('100%')
      }

      Button(this.installButtonLabel())
        .height(42)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .backgroundColor(this.store.theme.primary)
        .borderRadius(21)
        .width('100%')
        .enabled(this.canStartInstall())
        .onClick(() => {
          this.startInstall();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  GameRow(version: VersionSummary) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(version.id)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.typeLabel(version.type))
            .fontSize(10)
            .fontColor(version.type === MinecraftReleaseType.RELEASE
              ? this.store.theme.success : this.store.theme.warning)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(7)
        }
        Text(version.releaseTime.length > 0 ? `发布于 ${this.shortDate(version.releaseTime)}` : '—')
          .fontSize(11)
          .fontColor(this.store.theme.textSecondary)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Button('安装')
        .height(34)
        .fontSize(12)
        .fontColor('#FFFFFF')
        .backgroundColor(this.store.theme.primary)
        .borderRadius(17)
        .padding({ left: 16, right: 16 })
        .onClick(() => {
          this.openInstallMenu(version);
        })
    }
    .width('100%')
    .padding(12)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.store.theme.cardBg)
    .borderRadius(14)
    .border({ width: 1, color: this.store.theme.borderColor })
  }

  @Builder
  GamesTab() {
    Column({ space: 10 }) {
      if (this.selectedInstallVersion !== undefined) {
        this.InstallMenu(this.selectedInstallVersion)
      } else {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('整合包快捷导入')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.store.theme.textPrimary)
            Text('从本地选择 .mrpack / .zip，解析后确认实例名称即可开始安装')
              .fontSize(11)
              .fontColor(this.store.theme.textSecondary)
              .lineHeight(16)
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
        }
        .width('100%')
        .padding(12)
        .alignItems(VerticalAlign.Center)
        .backgroundColor(this.store.theme.cardBg)
        .borderRadius(14)
        .border({ width: 1, color: this.store.theme.borderColor })

        Row({ space: 6 }) {
          Text('下载源')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
          this.SourceChip(DownloadSourceType.BMCLAPI, 'BMCLAPI 镜像')
          this.SourceChip(DownloadSourceType.OFFICIAL, '官方源')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          TextInput({ placeholder: '搜索版本号，例如 1.20.1', text: this.keyword })
            .height(42)
            .fontSize(13)
            .fontColor(this.store.theme.textPrimary)
            .placeholderColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.cardBg)
            .borderRadius(12)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.keyword = value;
              this.visibleLimit = 40;
            })
          Button(this.store.versionsLoading ? '刷新中' : '刷新列表')
            .height(42)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(12)
            .padding({ left: 12, right: 12 })
            .enabled(!this.store.versionsLoading)
            .onClick(() => {
              this.store.refreshVersionList();
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          this.FilterChip('release', '正式版')
          this.FilterChip('snapshot', '快照')
          this.FilterChip('old', '远古版')
          Blank()
          Text(`匹配 ${this.matchingVersionCount()} 个`)
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.store.versionsLoading && this.store.versionListEntries.length === 0) {
          Row({ space: 8 }) {
            LoadingProgress()
              .width(24)
              .height(24)
              .color(this.store.theme.primary)
            Text('正在从下载源获取 version_manifest_v2.json...')
              .fontSize(13)
              .fontColor(this.store.theme.textSecondary)
          }
          .width('100%')
          .padding(24)
          .justifyContent(FlexAlign.Center)
        } else if (this.store.versionListEntries.length === 0) {
          EmptyStateView({
            store: this.store,
            title: '暂无版本清单',
            description: '点击“刷新列表”从 BMCLAPI 或官方源拉取版本列表。',
            actionText: '拉取版本列表',
            onAction: () => {
              this.store.refreshVersionList();
            }
          })
        } else {
          Column({ space: 8 }) {
            ForEach(this.visibleVersions(), (version: VersionSummary) => {
              this.GameRow(version)
            }, (version: VersionSummary) => version.id + version.type)
            if (this.matchingVersionCount() > this.visibleLimit) {
              Button(`加载更多（已显示 ${this.visibleLimit} / ${this.matchingVersionCount()}）`)
                .height(36)
                .fontSize(12)
                .fontColor(this.store.theme.primary)
                .backgroundColor(this.store.theme.cardBg)
                .borderRadius(18)
                .width('100%')
                .onClick(() => {
                  this.visibleLimit += 40;
                })
            }
          }
          .width('100%')
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  ModrinthResultCard(project: RemoteModSummary) {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text(project.title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${project.author} · ${project.downloads} 次下载`)
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Button(this.store.modrinthSelectedProjectId === project.projectId ? '收起' : '查看版本')
          .height(32)
          .fontSize(11)
          .fontColor(this.store.theme.primary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(16)
          .padding({ left: 10, right: 10 })
          .onClick(() => {
            if (this.store.modrinthSelectedProjectId === project.projectId) {
              this.store.collapseModrinthSelection();
            } else {
              this.openProjectVersions(project.projectId);
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      if (project.description.length > 0) {
        Text(project.description)
          .fontSize(12)
          .fontColor(this.store.theme.textSecondary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .lineHeight(18)
          .width('100%')
      }
      if (project.supportedLoaders.length > 0 || project.gameVersions.length > 0) {
        Text(`加载器: ${project.supportedLoaders.join(', ')} · 版本: ${project.gameVersions.slice(0, 4).join(', ')}`)
          .fontSize(11)
          .fontColor(this.store.theme.textSecondary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (this.store.modrinthSelectedProjectId === project.projectId) {
        Column({ space: 7 }) {
          if (this.store.modrinthVersionsLoading) {
            Text('正在加载适配当前实例的版本...')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
          } else if (this.store.modrinthVersions.length === 0) {
            Text('当前实例的 Minecraft 版本 / 加载器下没有可用文件。')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
          } else {
            ForEach(this.store.modrinthVersions, (version: RemoteModVersion) => {
              Row({ space: 8 }) {
                Column({ space: 2 }) {
                  Text(version.name)
                    .fontSize(13)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.store.theme.textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(`${version.versionNumber} · ${this.modFileSummary(version)} · ${version.loaders.join('/')}`)
                    .fontSize(11)
                    .fontColor(this.store.theme.textSecondary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Button(this.downloadingVersionId === version.versionId ? '下载中' : '下载')
                  .height(30)
                  .fontSize(11)
                  .fontColor('#FFFFFF')
                  .backgroundColor(this.store.theme.primary)
                  .borderRadius(15)
                  .padding({ left: 12, right: 12 })
                  .enabled(this.downloadingVersionId.length === 0)
                  .onClick(() => {
                    this.downloadModVersion(version);
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding(8)
              .backgroundColor(this.store.theme.surfaceBg)
              .borderRadius(8)
            }, (version: RemoteModVersion) => version.versionId)
          }
        }
        .width('100%')
        .padding(8)
        .alignItems(HorizontalAlign.Start)
        .backgroundColor(this.store.theme.sidebarBg)
        .borderRadius(10)
      }
    }
    .width('100%')
    .padding(12)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(this.store.theme.cardBg)
    .borderRadius(14)
    .border({ width: 1, color: this.store.theme.borderColor })
  }

  @Builder
  ModrinthTab() {
    Column({ space: 10 }) {
      Column({ space: 4 }) {
        Text(this.store.selectedInstance !== undefined
          ? `将按当前实例筛选: ${this.store.selectedInstance.id} · MC ${this.store.selectedInstance.minecraftVersion} · ${this.store.selectedInstance.modLoader}`
          : '尚未选择游戏实例：搜索将不附带版本与加载器过滤，请先选择实例后再下载。')
          .fontSize(12)
          .fontColor(this.store.selectedInstance !== undefined
            ? this.store.theme.textSecondary : this.store.theme.warning)
          .lineHeight(18)
          .width('100%')
      }
      .width('100%')
      Row({ space: 8 }) {
        TextInput({ placeholder: '搜索 Modrinth Mod，例如 sodium', text: this.modrinthKeyword })
          .height(42)
          .fontSize(13)
          .fontColor(this.store.theme.textPrimary)
          .placeholderColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.cardBg)
          .borderRadius(12)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.modrinthKeyword = value;
          })
        Button(this.store.modrinthSearchLoading ? '搜索中' : '搜索')
          .height(42)
          .fontSize(13)
          .fontColor('#FFFFFF')
          .backgroundColor(this.store.theme.primary)
          .borderRadius(12)
          .padding({ left: 14, right: 14 })
          .enabled(!this.store.modrinthSearchLoading)
          .onClick(() => {
            this.searchModrinth();
          })
      }
      .width('100%')
      if (this.store.modrinthSearchLoading) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(22)
            .height(22)
            .color(this.store.theme.primary)
          Text('正在查询 Modrinth API...')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
        }
        .width('100%')
        .padding(16)
        .justifyContent(FlexAlign.Center)
      } else if (this.store.modrinthResults.length === 0) {
        EmptyStateView({
          store: this.store,
          title: '搜索 Modrinth Mod',
          description: '输入关键词后点击搜索，结果会自动按当前实例的 Minecraft 版本与 Mod Loader 过滤。',
          actionText: ''
        })
      } else {
        Column({ space: 8 }) {
          ForEach(this.store.modrinthResults, (project: RemoteModSummary) => {
            this.ModrinthResultCard(project)
          }, (project: RemoteModSummary) => project.projectId)
        }
        .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private hasInstalledJavaMajor(majorVersion: number): boolean {
    for (const rt of this.store.javaRuntimes) {
      if (rt.majorVersion === majorVersion) {
        return true;
      }
    }
    return false;
  }

  private async startAutoInstallJdk(option: JavaRuntimeDownloadOption): Promise<void> {
    appChrome.downloadCenterVisible = true;
    await this.store.installJavaRuntimeOption(option);
  }

  @Builder
  RuntimeTab() {
    Column({ space: 12 }) {
      // One-click automatic OpenJDK downloader (like desktop HMCL).
      Column({ space: 10 }) {
        SectionHeader({
          store: this.store,
          icon: $r('sys.symbol.arrow_down_circle'),
          title: '自动下载配置 OpenJDK',
          subtitle: '适配 HarmonyOS 7 (arm64 / musl)，自动下载、原生解压并注册 JAVA_HOME（优先国内镜像源）。',
          actionText: this.store.javaCatalogLoading ? '刷新中' : '刷新清单',
          actionIcon: $r('sys.symbol.arrow_clockwise'),
          actionEnabled: !this.store.javaCatalogLoading,
          onAction: () => {
            this.store.refreshJavaDownloadCatalog();
          }
        })

        ForEach(this.store.availableJavaDownloads, (option: JavaRuntimeDownloadOption) => {
          Column({ space: 6 }) {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  Text(`Java ${option.majorVersion}`)
                    .fontSize(15)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.store.theme.textPrimary)
                  SoftBadge({
                    text: option.javaVersion,
                    textColor: this.store.theme.primary,
                    bgColor: this.store.theme.primarySoft
                  })
                  if (this.hasInstalledJavaMajor(option.majorVersion)) {
                    SoftBadge({
                      text: '已配置',
                      textColor: this.store.theme.success,
                      bgColor: this.store.theme.successSoft
                    })
                  }
                }
                .alignItems(VerticalAlign.Center)

                Text(option.recommendedFor)
                  .fontSize(11)
                  .fontColor(this.store.theme.textSecondary)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              Button(this.store.installingJavaId === option.id
                ? '安装中...'
                : (this.hasInstalledJavaMajor(option.majorVersion) ? '重新安装' : '一键下载'))
                .height(34)
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.hasInstalledJavaMajor(option.majorVersion)
                  ? this.store.theme.primary
                  : this.store.theme.onPrimary)
                .backgroundColor(this.hasInstalledJavaMajor(option.majorVersion)
                  ? this.store.theme.primarySoft
                  : this.store.theme.primary)
                .borderRadius(17)
                .padding({ left: 12, right: 12 })
                .flexShrink(0)
                .enabled(this.store.installingJavaId.length === 0)
                .onClick(() => {
                  this.startAutoInstallJdk(option);
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Text(`安装包: ${option.fileName} · 约 ${formatBytes(option.sizeBytes)}`)
              .fontSize(11)
              .fontColor(this.store.theme.textTertiary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
          .width('100%')
          .padding(12)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(this.store.theme.surfaceNested)
          .borderRadius(HMCL_RADIUS_INNER)
        }, (option: JavaRuntimeDownloadOption) => `${option.id}-${this.hasInstalledJavaMajor(option.majorVersion)}-${this.store.installingJavaId === option.id}`)
      }
      .width('100%')
      .padding(14)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(HMCL_RADIUS_CARD)
      .border({ width: 1, color: this.store.theme.borderColor })

      // Installed runtimes list.
      Column({ space: 10 }) {
        SectionHeader({
          store: this.store,
          icon: $r('sys.symbol.bolt_fill'),
          title: `已配置的 OpenJDK (${this.store.javaRuntimes.length})`,
          subtitle: '启动游戏时将自动按版本需求匹配最合适的 Java 主版本。'
        })

        if (this.store.javaRuntimes.length === 0) {
          EmptyStateView({
            store: this.store,
            icon: $r('sys.symbol.arrow_down_circle'),
            title: '尚未配置任何 OpenJDK',
            description: '直接点击上方任意版本的「一键下载」，HHMCL 会自动下载、解压并完成注册。',
            compact: true
          })
        } else {
          ForEach(this.store.javaRuntimes, (runtime: JavaRuntimeInfo) => {
            Column({ space: 6 }) {
              Row({ space: 8 }) {
                Text(runtime.name)
                  .fontSize(14)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.store.theme.textPrimary)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                SoftBadge({
                  text: `Java ${runtime.majorVersion}`,
                  textColor: this.store.theme.onPrimary,
                  bgColor: this.store.theme.primary
                })
              }
              .width('100%')

              Text(`${runtime.arch} · ${runtime.homeDir}`)
                .fontSize(11)
                .fontColor(this.store.theme.textSecondary)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')

              Row({ space: 8 }) {
                SoftBadge({
                  text: runtime.verified ? '校验通过' : '未验证',
                  textColor: runtime.verified ? this.store.theme.success : this.store.theme.warning,
                  bgColor: runtime.verified ? this.store.theme.successSoft : this.store.theme.warningSoft
                })
                Blank()
                Button('移除')
                  .height(28)
                  .fontSize(11)
                  .fontColor(this.store.theme.danger)
                  .backgroundColor(this.store.theme.dangerSoft)
                  .borderRadius(14)
                  .padding({ left: 12, right: 12 })
                  .onClick(() => {
                    this.store.removeJavaRuntime(runtime.id);
                  })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .padding(12)
            .alignItems(HorizontalAlign.Start)
            .backgroundColor(this.store.theme.surfaceNested)
            .borderRadius(HMCL_RADIUS_INNER)
          }, (runtime: JavaRuntimeInfo) => runtime.id)
        }
      }
      .width('100%')
      .padding(14)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(HMCL_RADIUS_CARD)
      .border({ width: 1, color: this.store.theme.borderColor })

      // Manual registration (advanced).
      Column({ space: 8 }) {
        SectionHeader({
          store: this.store,
          title: '手动导入本地 OpenJDK 目录（高级）',
          subtitle: '如果你已通过 hdc 手动推送了自定义 OHOS arm64 JDK，可在此输入路径注册。'
        })
        Row({ space: 8 }) {
          TextInput({ placeholder: '/data/.../jdk17 或应用沙箱 files/runtimes/...', text: this.jdkPath })
            .height(42)
            .fontSize(13)
            .fontColor(this.store.theme.textPrimary)
            .placeholderColor(this.store.theme.textTertiary)
            .backgroundColor(this.store.theme.surfaceNested)
            .borderRadius(12)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.jdkPath = value;
            })
          Button(this.registeringJdk ? '校验中' : '注册')
            .height(42)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.onPrimary)
            .backgroundColor(this.store.theme.primary)
            .borderRadius(12)
            .padding({ left: 14, right: 14 })
            .flexShrink(0)
            .enabled(!this.registeringJdk)
            .onClick(() => {
              this.registerJdk();
            })
        }
        .width('100%')
      }
      .width('100%')
      .padding(14)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(HMCL_RADIUS_CARD)
      .border({ width: 1, color: this.store.theme.borderColor })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text('下载与安装')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text('原版 / Fabric / Forge / NeoForge 安装、Modrinth Mod 市场与 OHOS OpenJDK 运行环境')
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')

        Row({ space: 8 }) {
          this.SubTabButton(0, '游戏本体')
          this.SubTabButton(1, 'Mod 市场')
          this.SubTabButton(2, '运行环境')
        }
        .width('100%')

        Scroll() {
          Column() {
            if (this.subTab === 0) {
              this.GamesTab()
            } else if (this.subTab === 1) {
              this.ModrinthTab()
            } else {
              this.RuntimeTab()
            }
          }
          .width('100%')
          .padding({ bottom: 108 })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Auto)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 16 })
      .alignItems(HorizontalAlign.Start)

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
    }
    .width('100%')
    .height('100%')
  }
}
