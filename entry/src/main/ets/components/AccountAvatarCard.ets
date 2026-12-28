import { AccountProfile, AccountType } from 'hmcl_core';
import { HMCL_RADIUS_CARD, HmclThemePalette } from '../theme/HmclTheme';
import { LauncherStore, launcherStore } from '../state/LauncherStore';
import { SoftBadge } from './HmclUi';
import { MinecraftAvatar } from './MinecraftAvatar';

/**
 * UI 2.0 HMCL account summary card with clean avatar, translucent badge,
 * shortened UUID, and switch trigger.
 */
@ComponentV2
export struct AccountAvatarCard {
  @Param store: LauncherStore = launcherStore;
  @Param compact: boolean = false;
  @Event onSwitch: () => void = () => {
  };

  private accountTypeLabel(type: AccountType): string {
    if (type === AccountType.MICROSOFT) {
      return '微软正版';
    }
    if (type === AccountType.AUTHLIB_INJECTOR) {
      return '外置登录';
    }
    return '离线账号';
  }

  private accountTypeColor(type: AccountType, theme: HmclThemePalette): string {
    if (type === AccountType.MICROSOFT) {
      return theme.success;
    }
    if (type === AccountType.AUTHLIB_INJECTOR) {
      return theme.warning;
    }
    return theme.primary;
  }

  private accountTypeSoft(type: AccountType, theme: HmclThemePalette): string {
    if (type === AccountType.MICROSOFT) {
      return theme.successSoft;
    }
    if (type === AccountType.AUTHLIB_INJECTOR) {
      return theme.warningSoft;
    }
    return theme.primarySoft;
  }

  private shortUuid(uuid: string): string {
    if (uuid.length <= 14) {
      return uuid;
    }
    return uuid.substring(0, 8) + '…' + uuid.substring(uuid.length - 4);
  }

  build() {
    Row({ space: 12 }) {
      if (this.store.selectedAccount !== undefined) {
        Stack() {
          MinecraftAvatar({
            account: this.store.selectedAccount,
            avatarSize: this.compact ? 40 : 46,
            skinPath: this.store.skinPathForAccount(this.store.selectedAccount.id),
            cornerRadius: this.compact ? 14 : 16
          })
        }
        .width(this.compact ? 40 : 46)
        .height(this.compact ? 40 : 46)
        .borderRadius(this.compact ? 14 : 16)
        .clip(true)

        Column({ space: 4 }) {
          Text(this.store.selectedAccount.username)
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.theme.textPrimary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row({ space: 6 }) {
            SoftBadge({
              text: this.accountTypeLabel(this.store.selectedAccount.type),
              textColor: this.accountTypeColor(this.store.selectedAccount.type, this.store.theme),
              bgColor: this.accountTypeSoft(this.store.selectedAccount.type, this.store.theme)
            })
            if (!this.compact) {
              Text(this.shortUuid(this.store.selectedAccount.uuid))
                .fontSize(11)
                .fontColor(this.store.theme.textTertiary)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Row({ space: 3 }) {
          Text('切换')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.store.theme.primary)
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(12)
            .fontColor([this.store.theme.primary])
        }
        .height(32)
        .padding({ left: 10, right: 8 })
        .backgroundColor(this.store.theme.primarySoft)
        .borderRadius(16)
        .flexShrink(0)
        .onClick(() => {
          this.onSwitch();
        })
      } else {
        Stack() {
          SymbolGlyph($r('sys.symbol.person_fill'))
            .fontSize(20)
            .fontColor([this.store.theme.textSecondary])
        }
        .width(42)
        .height(42)
        .borderRadius(14)
        .backgroundColor(this.store.theme.surfaceNested)

        Column({ space: 2 }) {
          Text('尚未选择账号')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.store.theme.textPrimary)
          Text('添加离线、微软正版或外置登录账号')
            .fontSize(12)
            .fontColor(this.store.theme.textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Button('登录')
          .height(32)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.store.theme.onPrimary)
          .backgroundColor(this.store.theme.primary)
          .borderRadius(16)
          .padding({ left: 14, right: 14 })
          .flexShrink(0)
          .onClick(() => {
            this.onSwitch();
          })
      }
    }
    .width('100%')
    .padding(this.compact ? 11 : 14)
    .alignItems(VerticalAlign.Center)
    .backgroundColor(this.store.theme.cardBg)
    .borderRadius(this.compact ? 16 : HMCL_RADIUS_CARD)
    .border({ width: 1, color: this.store.theme.borderColor })
    .onClick(() => {
      this.onSwitch();
    })
  }
}
