import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { AccountProfile, AccountType, CoreResult, DeviceCodeChallenge } from 'hmcl_core';
import { EmptyStateView } from '../../components/EmptyStateView';
import { MinecraftAvatar } from '../../components/MinecraftAvatar';
import {
  copyTextToClipboard,
  LauncherStore,
  launcherStore,
  openExternalUrl
} from '../../state/LauncherStore';

/**
 * Account management page: offline accounts, Microsoft Device Code login and
 * Authlib-Injector external login.
 */
@ComponentV2
export struct AccountsView {
  @Param store: LauncherStore = launcherStore;

  @Local offlineDialog: boolean = false;
  @Local offlineUsername: string = '';
  @Local offlineCustomUuid: string = '';
  @Local offlineError: string = '';
  @Local creatingOffline: boolean = false;

  @Local msDialog: boolean = false;
  @Local msCopyHint: string = '';
  @Local msAuthTab: string = 'webview';
  @Local msWebOverlay: boolean = false;
  @Local msWebUrl: string = '';
  @Local msWebLoading: boolean = false;
  private msWebController: webview.WebviewController = new webview.WebviewController();
  private liveCodeHandled: boolean = false;
  private readonly msRedirectPrefix: string = 'https://login.live.com/oauth20_desktop.srf';

  @Local authlibDialog: boolean = false;
  @Local authlibUrl: string = '';
  @Local authlibUsername: string = '';
  @Local authlibPassword: string = '';

  @Local deleteTargetId: string = '';

  aboutToAppear(): void {
    this.store.refreshAccounts();
  }

  private typeLabel(type: AccountType): string {
    if (type === AccountType.MICROSOFT) {
      return '微软正版';
    }
    if (type === AccountType.AUTHLIB_INJECTOR) {
      return '外置登录';
    }
    return '离线账号';
  }

  private typeColor(type: AccountType): string {
    if (type === AccountType.MICROSOFT) {
      return this.store.theme.success;
    }
    if (type === AccountType.AUTHLIB_INJECTOR) {
      return this.store.theme.warning;
    }
    return this.store.theme.primary;
  }

  private initialOf(account: AccountProfile): string {
    if (account.username.length === 0) {
      return '?';
    }
    return account.username.substring(0, 1).toUpperCase();
  }

  private shortUuid(uuid: string): string {
    if (uuid.length <= 16) {
      return uuid;
    }
    return uuid.substring(0, 8) + '…' + uuid.substring(uuid.length - 6);
  }

  private async useAccount(accountId: string): Promise<void> {
    await this.store.selectAccount(accountId);
  }

  private async confirmDelete(): Promise<void> {
    if (this.deleteTargetId.length === 0) {
      return;
    }
    const id: string = this.deleteTargetId;
    this.deleteTargetId = '';
    await this.store.deleteAccount(id);
  }

  private openOfflineDialog(): void {
    this.offlineUsername = '';
    this.offlineCustomUuid = '';
    this.offlineError = '';
    this.offlineDialog = true;
  }

  private async createOffline(): Promise<void> {
    if (this.creatingOffline) {
      return;
    }
    this.creatingOffline = true;
    this.offlineError = '';
    const custom: string = this.offlineCustomUuid.trim();
    const result: CoreResult<AccountProfile> = await this.store.createOfflineAccount(
      this.offlineUsername.trim(),
      custom.length > 0 ? custom : undefined
    );
    this.creatingOffline = false;
    if (result.ok) {
      this.offlineDialog = false;
    } else if (result.error !== undefined) {
      this.offlineError = result.error.message;
    }
  }

  private openMicrosoftDialog(): void {
    if (!this.store.microsoftLoginBusy) {
      this.store.resetMicrosoftLoginState();
    }
    this.msCopyHint = '';
    this.msAuthTab = 'webview';
    this.msWebOverlay = false;
    this.liveCodeHandled = false;
    this.msDialog = true;
  }

  private closeMicrosoftDialog(): void {
    this.msWebOverlay = false;
    this.msWebLoading = false;
    this.liveCodeHandled = false;
    this.msDialog = false;
    this.store.resetMicrosoftLoginState();
  }

  private openMicrosoftWebLogin(): void {
    if (this.store.microsoftLoginBusy) {
      return;
    }
    try {
      webview.WebCookieManager.clearAllCookiesSync();
    } catch (error) {
      // Cookie clearing failure should not block opening the login page.
    }
    this.liveCodeHandled = false;
    this.store.microsoftLoginStatus = '';
    this.msWebUrl = this.store.getMicrosoftLiveAuthorizeUrl();
    this.msWebLoading = true;
    this.msWebOverlay = true;
  }

  private closeMicrosoftWebOverlay(): void {
    this.msWebOverlay = false;
    this.msWebLoading = false;
    this.liveCodeHandled = false;
  }

  private extractQueryParam(url: string, paramKey: string): string {
    let query: string = '';
    const queryIndex: number = url.indexOf('?');
    if (queryIndex >= 0) {
      const rest: string = url.substring(queryIndex + 1);
      const hashInRest: number = rest.indexOf('#');
      query = hashInRest >= 0 ? rest.substring(0, hashInRest) : rest;
    } else {
      const hashIndex: number = url.indexOf('#');
      if (hashIndex >= 0) {
        query = url.substring(hashIndex + 1);
      }
    }
    if (query.length === 0) {
      return '';
    }
    const pairs: string[] = query.split('&');
    const prefix: string = paramKey + '=';
    for (const pair of pairs) {
      if (pair.startsWith(prefix)) {
        const raw: string = pair.substring(prefix.length).split('+').join(' ');
        try {
          return decodeURIComponent(raw);
        } catch (error) {
          return raw;
        }
      }
    }
    return '';
  }

  private handleMsRedirectUrl(url: string): boolean {
    if (!url.startsWith(this.msRedirectPrefix)) {
      return false;
    }
    if (this.liveCodeHandled) {
      return true;
    }
    const code: string = this.extractQueryParam(url, 'code');
    const errorCode: string = this.extractQueryParam(url, 'error');
    const errorDescription: string = this.extractQueryParam(url, 'error_description');
    if (code.length === 0 && errorCode.length === 0) {
      return false;
    }
    this.liveCodeHandled = true;
    this.msWebOverlay = false;
    this.msWebLoading = false;
    if (code.length > 0) {
      this.finishLiveWebLogin(code);
      return true;
    }
    const friendlyMsg: string = errorCode === 'access_denied'
      ? '已取消 Microsoft 授权登录'
      : (errorDescription.length > 0 ? `Microsoft 授权失败: ${errorDescription}` : `Microsoft 授权失败: ${errorCode}`);
    this.store.microsoftLoginStatus = friendlyMsg;
    this.store.showBanner(errorCode === 'access_denied' ? 'warning' : 'error', friendlyMsg);
    return true;
  }

  private async finishLiveWebLogin(authCode: string): Promise<void> {
    const result: CoreResult<AccountProfile> = await this.store.loginMicrosoftWithLiveCode(authCode);
    if (result.ok) {
      this.msDialog = false;
    }
  }

  private async requestDeviceCode(): Promise<void> {
    this.msCopyHint = '';
    await this.store.requestMicrosoftDeviceCode();
  }

  private async continueMicrosoftLogin(): Promise<void> {
    if (this.store.microsoftChallenge === undefined) {
      this.store.showBanner('warning', '请先获取 Microsoft 设备代码');
      return;
    }
    const challenge: DeviceCodeChallenge = this.store.microsoftChallenge;
    const result: CoreResult<AccountProfile> = await this.store.completeMicrosoftLogin(challenge);
    if (result.ok) {
      this.msDialog = false;
    }
  }

  private async copyDeviceCode(): Promise<void> {
    if (this.store.microsoftChallenge === undefined) {
      return;
    }
    const ok: boolean = await copyTextToClipboard(this.store.microsoftChallenge.userCode);
    this.msCopyHint = ok ? '设备代码已复制到剪贴板' : '复制失败，请手动选择代码';
    this.store.showBanner(ok ? 'success' : 'error', this.msCopyHint);
  }

  private async openMicrosoftBrowser(): Promise<void> {
    if (this.store.microsoftChallenge === undefined) {
      return;
    }
    try {
      const hostContext: common.Context | undefined = this.getUIContext().getHostContext();
      if (hostContext === undefined) {
        this.store.showBanner('error', '无法获取应用上下文，请手动访问验证地址');
        return;
      }
      const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
      const ok: boolean = await openExternalUrl(context, this.store.microsoftChallenge.verificationUri);
      if (!ok) {
        this.store.showBanner('error', '无法打开系统浏览器，请手动访问验证地址');
      }
    } catch (error) {
      this.store.showBanner('error', '无法获取上下文或打开浏览器');
    }
  }

  private challengeUserCode(): string {
    return this.store.microsoftChallenge !== undefined ? this.store.microsoftChallenge.userCode : '';
  }

  private challengeVerificationUri(): string {
    return this.store.microsoftChallenge !== undefined
      ? this.store.microsoftChallenge.verificationUri
      : '';
  }

  private challengeMessage(): string {
    return this.store.microsoftChallenge !== undefined ? this.store.microsoftChallenge.message : '';
  }

  private openAuthlibDialog(): void {
    this.authlibDialog = true;
  }

  private closeAuthlibDialog(): void {
    this.authlibPassword = '';
    this.authlibDialog = false;
    this.store.resetAuthlibState();
  }

  private async detectAuthlib(): Promise<void> {
    await this.store.detectAuthlibServer(this.authlibUrl.trim());
  }

  private async loginAuthlib(): Promise<void> {
    const apiRoot: string = this.store.authlibMeta !== undefined
      ? this.store.authlibMeta.apiRoot
      : this.authlibUrl.trim();
    if (apiRoot.length === 0) {
      this.store.showBanner('warning', '请先输入外置登录服务器地址并检测');
      return;
    }
    if (this.authlibUsername.trim().length === 0 || this.authlibPassword.length === 0) {
      this.store.showBanner('warning', '请输入外置登录账号与密码');
      return;
    }
    const result: CoreResult<AccountProfile[]> = await this.store.loginAuthlib(
      apiRoot,
      this.authlibUsername.trim(),
      this.authlibPassword
    );
    if (result.ok) {
      this.authlibPassword = '';
      this.authlibDialog = false;
    }
  }

  @Builder
  AccountRow(account: AccountProfile) {
    Column({ space: 7 }) {
      Row({ space: 10 }) {
        Stack() {
          MinecraftAvatar({
            account: account,
            avatarSize: 42,
            skinPath: this.store.skinPathForAccount(account.id),
            cornerRadius: 21
          })
        }
        .width(42)
        .height(42)
        .borderRadius(21)
        .clip(true)
        Column({ space: 4 }) {
          Row({ space: 6 }) {
            Text(account.username)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.store.theme.textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (account.selected) {
              Text('当前选中')
                .fontSize(10)
                .fontColor('#FFFFFF')
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .backgroundColor(this.store.theme.success)
                .borderRadius(8)
            }
          }
          .width('100%')
          Row({ space: 6 }) {
            Text(this.typeLabel(account.type))
              .fontSize(10)
              .fontColor('#FFFFFF')
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .backgroundColor(this.typeColor(account.type))
              .borderRadius(8)
            Text(this.shortUuid(account.uuid))
              .fontSize(11)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          if (account.authServerUrl !== undefined) {
            Text(account.authServerUrl)
              .fontSize(10)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      Row({ space: 8 }) {
        if (!account.selected) {
          Button('切换使用')
            .height(32)
            .fontSize(11)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(16)
            .padding({ left: 12, right: 12 })
            .onClick(() => {
              this.useAccount(account.id);
            })
        }
        Blank()
        Button('删除账号')
          .height(32)
          .fontSize(11)
          .fontColor(this.store.theme.danger)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(16)
          .padding({ left: 12, right: 12 })
          .onClick(() => {
            this.deleteTargetId = account.id;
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
    .border({ width: 1, color: account.selected ? this.store.theme.primary : this.store.theme.borderColor })
  }

  @Builder
  OfflineDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick(() => {
          if (!this.creatingOffline) {
            this.offlineDialog = false;
          }
        })
      Column({ space: 10 }) {
        Text('添加离线账号')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.theme.textPrimary)
        Text('用户名支持中文、英文、数字、下划线，长度 1~16。')
          .fontSize(12)
          .fontColor(this.store.theme.textSecondary)
          .width('100%')
        TextInput({ placeholder: '游戏用户名（必填）', text: this.offlineUsername })
          .height(42)
          .fontSize(13)
          .fontColor(this.store.theme.textPrimary)
          .placeholderColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(10)
          .width('100%')
          .onChange((value: string) => {
            this.offlineUsername = value;
            this.offlineError = '';
          })
        TextInput({ placeholder: '自定义 UUID（可选，32 位十六进制或标准带连字符 UUID）', text: this.offlineCustomUuid })
          .height(42)
          .fontSize(13)
          .fontColor(this.store.theme.textPrimary)
          .placeholderColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(10)
          .width('100%')
          .onChange((value: string) => {
            this.offlineCustomUuid = value;
            this.offlineError = '';
          })
        if (this.offlineError.length > 0) {
          Text(this.offlineError)
            .fontSize(12)
            .fontColor(this.store.theme.danger)
            .width('100%')
        }
        Row({ space: 8 }) {
          Button('取消')
            .height(38)
            .fontSize(13)
            .fontColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(19)
            .layoutWeight(1)
            .onClick(() => {
              this.offlineDialog = false;
            })
          Button(this.creatingOffline ? '创建中...' : '创建并选中')
            .height(38)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(19)
            .layoutWeight(1)
            .enabled(!this.creatingOffline)
            .onClick(() => {
              this.createOffline();
            })
        }
        .width('100%')
      }
      .width('90%')
      .constraintSize({ maxWidth: 480 })
      .padding(16)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(16)
      .border({ width: 1, color: this.store.theme.borderColor })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  MicrosoftDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick(() => {
          this.closeMicrosoftDialog();
        })
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text('微软正版登录')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.theme.textPrimary)
            .layoutWeight(1)
          Button('关闭')
            .height(30)
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(15)
            .onClick(() => {
              this.closeMicrosoftDialog();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Row({ space: 6 }) {
          Button('网页登录（推荐）')
            .height(34)
            .fontSize(12)
            .fontColor(this.msAuthTab === 'webview' ? '#FFFFFF' : this.store.theme.textSecondary)
            .backgroundColor(this.msAuthTab === 'webview' ? this.store.theme.primary : this.store.theme.surfaceBg)
            .borderRadius(17)
            .layoutWeight(1)
            .onClick(() => {
              this.msAuthTab = 'webview';
            })
          Button('设备代码（自定义 ClientId）')
            .height(34)
            .fontSize(11)
            .fontColor(this.msAuthTab === 'device_code' ? '#FFFFFF' : this.store.theme.textSecondary)
            .backgroundColor(this.msAuthTab === 'device_code' ? this.store.theme.primary : this.store.theme.surfaceBg)
            .borderRadius(17)
            .layoutWeight(1)
            .onClick(() => {
              this.msAuthTab = 'device_code';
            })
        }
        .width('100%')
        if (this.msAuthTab === 'webview') {
          Text('使用 Minecraft 官方公共客户端直接打开微软登录页完成授权，无需配置 Azure ClientId，开箱即用。')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(18)
            .width('100%')
          if (this.store.microsoftLoginStatus.length > 0) {
            Row({ space: 8 }) {
              if (this.store.microsoftLoginBusy) {
                LoadingProgress()
                  .width(18)
                  .height(18)
                  .color(this.store.theme.primary)
              }
              Text(this.store.microsoftLoginStatus)
                .fontSize(12)
                .fontColor(this.store.microsoftLoginBusy ? this.store.theme.primary : this.store.theme.textSecondary)
                .lineHeight(18)
                .layoutWeight(1)
            }
            .width('100%')
            .padding(10)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(10)
            .alignItems(VerticalAlign.Top)
          }
          Button(this.store.microsoftLoginBusy ? '正在验证登录...' : '打开微软官方登录页')
            .height(42)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.success)
            .borderRadius(21)
            .width('100%')
            .enabled(!this.store.microsoftLoginBusy)
            .onClick(() => {
              this.openMicrosoftWebLogin();
            })
          Text('登录过程中将自动清除旧会话 Cookie，方便切换微软账号；登录成功后会自动同步正版皮肤头像。')
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(16)
            .width('100%')
        } else {
          Text('步骤：1) 获取设备代码  2) 复制代码并打开浏览器输入  3) 完成授权后点击开始轮询。')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(18)
            .width('100%')
          if (this.store.microsoftChallenge !== undefined) {
            Column({ space: 8 }) {
              Text('请在浏览器中输入以下 8 位设备代码')
                .fontSize(12)
                .fontColor(this.store.theme.textSecondary)
              Text(this.challengeUserCode())
                .fontSize(30)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.store.theme.primary)
                .letterSpacing(4)
                .textAlign(TextAlign.Center)
                .width('100%')
              Text(this.challengeVerificationUri())
                .fontSize(12)
                .fontColor(this.store.theme.primary)
                .textAlign(TextAlign.Center)
                .width('100%')
              if (this.challengeMessage().length > 0) {
                Text(this.challengeMessage())
                  .fontSize(11)
                  .fontColor(this.store.theme.textSecondary)
                  .textAlign(TextAlign.Center)
                  .lineHeight(16)
                  .width('100%')
              }
              Row({ space: 8 }) {
                Button('复制设备代码')
                  .height(36)
                  .fontSize(12)
                  .fontColor('#FFFFFF')
                  .backgroundColor(this.store.theme.primary)
                  .borderRadius(18)
                  .layoutWeight(1)
                  .onClick(() => {
                    this.copyDeviceCode();
                  })
                Button('打开浏览器授权')
                  .height(36)
                  .fontSize(12)
                  .fontColor(this.store.theme.primary)
                  .backgroundColor(this.store.theme.surfaceBg)
                  .borderRadius(18)
                  .layoutWeight(1)
                  .onClick(() => {
                    this.openMicrosoftBrowser();
                  })
              }
              .width('100%')
              if (this.msCopyHint.length > 0) {
                Text(this.msCopyHint)
                  .fontSize(11)
                  .fontColor(this.store.theme.success)
                  .textAlign(TextAlign.Center)
                  .width('100%')
              }
            }
            .width('100%')
            .padding(12)
            .alignItems(HorizontalAlign.Center)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(12)
          }
          if (this.store.microsoftLoginStatus.length > 0) {
            Row({ space: 8 }) {
              if (this.store.microsoftLoginBusy) {
                LoadingProgress()
                  .width(18)
                  .height(18)
                  .color(this.store.theme.primary)
              }
              Text(this.store.microsoftLoginStatus)
                .fontSize(12)
                .fontColor(this.store.microsoftLoginBusy ? this.store.theme.primary : this.store.theme.textSecondary)
                .lineHeight(18)
                .layoutWeight(1)
            }
            .width('100%')
            .padding(10)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(10)
            .alignItems(VerticalAlign.Top)
          }
          Row({ space: 8 }) {
            Button(this.store.microsoftLoginBusy ? '正在请求...' : '获取设备代码')
              .height(38)
              .fontSize(12)
              .fontColor('#FFFFFF')
              .backgroundColor(this.store.theme.primary)
              .borderRadius(19)
              .layoutWeight(1)
              .enabled(!this.store.microsoftLoginBusy)
              .onClick(() => {
                this.requestDeviceCode();
              })
            Button(this.store.microsoftLoginBusy ? '轮询登录中...' : '我已授权，开始轮询')
              .height(38)
              .fontSize(12)
              .fontColor('#FFFFFF')
              .backgroundColor(this.store.theme.primaryDark)
              .borderRadius(19)
              .layoutWeight(1)
              .enabled(!this.store.microsoftLoginBusy && this.store.microsoftChallenge !== undefined)
              .onClick(() => {
                this.continueMicrosoftLogin();
              })
          }
          .width('100%')
          Text('ClientId 可在设置页配置；首次使用请先在 Azure 门户注册支持个人账户与 Device Code 公共客户端流的应用。')
            .fontSize(11)
            .fontColor(this.store.theme.textSecondary)
            .lineHeight(16)
            .width('100%')
        }
      }
      .width('92%')
      .constraintSize({ maxWidth: 520 })
      .padding(16)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(16)
      .border({ width: 1, color: this.store.theme.borderColor })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  MicrosoftWebOverlay() {
    Column() {
      Row({ space: 8 }) {
        Text('微软正版登录')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.store.theme.textPrimary)
          .layoutWeight(1)
        if (this.msWebLoading) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(this.store.theme.primary)
        }
        Button('关闭')
          .height(32)
          .fontSize(12)
          .fontColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(16)
          .padding({ left: 12, right: 12 })
          .onClick(() => {
            this.closeMicrosoftWebOverlay();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 10 })
      .backgroundColor(this.store.theme.cardBg)
      .border({ width: { bottom: 1 }, color: this.store.theme.borderColor })
      .alignItems(VerticalAlign.Center)

      Web({ src: this.msWebUrl, controller: this.msWebController })
        .layoutWeight(1)
        .width('100%')
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .cacheMode(CacheMode.Default)
        .onLoadIntercept((event: OnLoadInterceptEvent): boolean => {
          const url: string = event.data.getRequestUrl();
          return this.handleMsRedirectUrl(url);
        })
        .onPageBegin((event: OnPageBeginEvent): void => {
          this.msWebLoading = true;
          if (event.url.length > 0) {
            this.handleMsRedirectUrl(event.url);
          }
        })
        .onPageEnd((): void => {
          this.msWebLoading = false;
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.store.theme.cardBg)
  }

  @Builder
  AuthlibDialog() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#88000000')
        .onClick(() => {
          if (!this.store.authlibBusy) {
            this.closeAuthlibDialog();
          }
        })
      Column({ space: 9 }) {
        Row({ space: 8 }) {
          Text('外置登录 · Authlib-Injector')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.theme.textPrimary)
            .layoutWeight(1)
          Button('关闭')
            .height(30)
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(15)
            .onClick(() => {
              if (!this.store.authlibBusy) {
                this.closeAuthlibDialog();
              }
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text('输入皮肤的 Yggdrasil API 根地址（可省略 https://）。先检测服务器，再输入账号密码登录。')
          .fontSize(12)
          .fontColor(this.store.theme.textSecondary)
          .lineHeight(18)
          .width('100%')
        Row({ space: 8 }) {
          TextInput({ placeholder: '例如 https://littleskin.cn/api/yggdrasil', text: this.authlibUrl })
            .height(40)
            .fontSize(12)
            .fontColor(this.store.theme.textPrimary)
            .placeholderColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(10)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.authlibUrl = value;
            })
          Button(this.store.authlibBusy ? '检测中' : '检测服务器')
            .height(40)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(12)
            .padding({ left: 12, right: 12 })
            .enabled(!this.store.authlibBusy)
            .onClick(() => {
              this.detectAuthlib();
            })
        }
        .width('100%')
        if (this.store.authlibMeta !== undefined) {
          Column({ space: 3 }) {
            Text(this.store.authlibMeta.serverName.length > 0
              ? this.store.authlibMeta.serverName : '未命名外置登录服务器')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.store.theme.success)
              .width('100%')
            Text(`API: ${this.store.authlibMeta.apiRoot}`)
              .fontSize(11)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(`实现: ${this.store.authlibMeta.implementationName} ${this.store.authlibMeta.implementationVersion} · skinDomains: ${this.store.authlibMeta.skinDomains.length}`)
              .fontSize(11)
              .fontColor(this.store.theme.textSecondary)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
          .width('100%')
          .padding(10)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(10)
        }
        TextInput({ placeholder: '邮箱或用户名', text: this.authlibUsername })
          .height(40)
          .fontSize(12)
          .fontColor(this.store.theme.textPrimary)
          .placeholderColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(10)
          .width('100%')
          .onChange((value: string) => {
            this.authlibUsername = value;
          })
        TextInput({ placeholder: '密码', text: this.authlibPassword })
          .type(InputType.Password)
          .height(40)
          .fontSize(12)
          .fontColor(this.store.theme.textPrimary)
          .placeholderColor(this.store.theme.textSecondary)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(10)
          .width('100%')
          .onChange((value: string) => {
            this.authlibPassword = value;
          })
        if (this.store.authlibStatus.length > 0) {
          Row({ space: 8 }) {
            if (this.store.authlibBusy) {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(this.store.theme.primary)
            }
            Text(this.store.authlibStatus)
              .fontSize(12)
              .fontColor(this.store.authlibBusy ? this.store.theme.primary : this.store.theme.textSecondary)
              .lineHeight(18)
              .layoutWeight(1)
          }
          .width('100%')
          .padding(8)
          .backgroundColor(this.store.theme.surfaceBg)
          .borderRadius(8)
          .alignItems(VerticalAlign.Top)
        }
        Row({ space: 8 }) {
          Button('取消')
            .height(38)
            .fontSize(13)
            .fontColor(this.store.theme.textSecondary)
            .backgroundColor(this.store.theme.surfaceBg)
            .borderRadius(19)
            .layoutWeight(1)
            .enabled(!this.store.authlibBusy)
            .onClick(() => {
              this.closeAuthlibDialog();
            })
          Button(this.store.authlibBusy ? '处理中...' : '登录外置账号')
            .height(38)
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(19)
            .layoutWeight(1)
            .enabled(!this.store.authlibBusy)
            .onClick(() => {
              this.loginAuthlib();
            })
        }
        .width('100%')
      }
      .width('92%')
      .constraintSize({ maxWidth: 520 })
      .padding(16)
      .backgroundColor(this.store.theme.cardBg)
      .borderRadius(16)
      .border({ width: 1, color: this.store.theme.borderColor })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Button('返回')
            .height(34)
            .fontSize(12)
            .fontColor(this.store.theme.primary)
            .backgroundColor(this.store.theme.cardBg)
            .borderRadius(17)
            .padding({ left: 12, right: 12 })
            .onClick(() => {
              this.store.closeAccounts();
            })
          Column({ space: 2 }) {
            Text('账号管理')
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(`共 ${this.store.accounts.length} 个账号 · 当前：${this.store.selectedAccount !== undefined ? this.store.selectedAccount.username : '未选择'}`)
              .fontSize(12)
              .fontColor(this.store.theme.textSecondary)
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
              this.store.refreshAccounts();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          Button('添加离线账号')
            .height(38)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.primary)
            .borderRadius(19)
            .layoutWeight(1)
            .onClick(() => {
              this.openOfflineDialog();
            })
          Button('微软正版登录')
            .height(38)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.success)
            .borderRadius(19)
            .layoutWeight(1)
            .onClick(() => {
              this.openMicrosoftDialog();
            })
          Button('外置登录')
            .height(38)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .backgroundColor(this.store.theme.warning)
            .borderRadius(19)
            .layoutWeight(1)
            .onClick(() => {
              this.openAuthlibDialog();
            })
        }
        .width('100%')

        if (this.store.accounts.length === 0) {
          EmptyStateView({
            store: this.store,
            title: '还没有账号',
            description: '可以添加离线账号（仅本地使用），或通过微软 Device Code 登录正版账户，或使用外置登录（Authlib-Injector）。',
            actionText: '添加离线账号',
            onAction: () => {
              this.openOfflineDialog();
            }
          })
        } else {
          Scroll() {
            Column({ space: 8 }) {
              ForEach(this.store.accounts, (account: AccountProfile) => {
                this.AccountRow(account)
              }, (account: AccountProfile) => account.id)
            }
            .width('100%')
            .padding({ bottom: 24 })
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

      if (this.offlineDialog) {
        this.OfflineDialog()
      }
      if (this.msDialog) {
        this.MicrosoftDialog()
      }
      if (this.msWebOverlay) {
        this.MicrosoftWebOverlay()
      }
      if (this.authlibDialog) {
        this.AuthlibDialog()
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
            Text('确认删除账号')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.store.theme.textPrimary)
            Text(`将删除账号配置与本地登录令牌：\n${this.deleteTargetId}\n如删除的是当前账号，会自动切换到下一个可用账号。`)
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
    }
    .width('100%')
    .height('100%')
  }
}
