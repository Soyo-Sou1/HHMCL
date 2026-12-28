/**
 * HMCL-Harmony UI 2.0 design tokens (HarmonyOS 7 / ArkUI V2).
 *
 * Layering model (back -> front):
 *   surfaceBg      page background (fills the whole window incl. safe areas)
 *   cardBg         primary cards
 *   surfaceNested  controls / rows nested inside cards
 * Soft colors (`*Soft`) are translucent ARGB tints used for badges & chips.
 */
export interface HmclThemePalette {
  id: string;
  name: string;
  isDark: boolean;
  primary: string;
  primaryDark: string;
  primarySoft: string;
  onPrimary: string;
  accent: string;
  surfaceBg: string;
  cardBg: string;
  surfaceNested: string;
  sidebarBg: string;
  navBg: string;
  textPrimary: string;
  textSecondary: string;
  textTertiary: string;
  borderColor: string;
  divider: string;
  success: string;
  successSoft: string;
  warning: string;
  warningSoft: string;
  danger: string;
  dangerSoft: string;
  heroStart: string;
  heroEnd: string;
  shadow: string;
  scrim: string;
}

/** Corner radius scale (vp). */
export const HMCL_RADIUS_HERO: number = 24;
export const HMCL_RADIUS_CARD: number = 20;
export const HMCL_RADIUS_INNER: number = 14;
export const HMCL_RADIUS_CHIP: number = 10;

/** Typography scale (fp). */
export const HMCL_FONT_PAGE: number = 20;
export const HMCL_FONT_TITLE: number = 16;
export const HMCL_FONT_BODY: number = 14;
export const HMCL_FONT_CAPTION: number = 12;
export const HMCL_FONT_MICRO: number = 11;

/** Width breakpoint (vp) between phone portrait and landscape / foldable. */
export const HMCL_WIDE_BREAKPOINT: number = 600;

export const HMCL_BLUE_THEME: HmclThemePalette = {
  id: 'hmcl_blue',
  name: 'HMCL 经典蓝',
  isDark: false,
  primary: '#2F6FED',
  primaryDark: '#1D55C8',
  primarySoft: '#1A2F6FED',
  onPrimary: '#FFFFFF',
  accent: '#5AA9FF',
  surfaceBg: '#F2F5FA',
  cardBg: '#FFFFFF',
  surfaceNested: '#F1F4F9',
  sidebarBg: '#EAF0F9',
  navBg: '#FFFFFF',
  textPrimary: '#141B2D',
  textSecondary: '#5E6B80',
  textTertiary: '#8C96A8',
  borderColor: '#E3E8F0',
  divider: '#EDF1F6',
  success: '#1F9D55',
  successSoft: '#1A1F9D55',
  warning: '#E07B00',
  warningSoft: '#1AE07B00',
  danger: '#E0383E',
  dangerSoft: '#1AE0383E',
  heroStart: '#2A62DE',
  heroEnd: '#4FA0FF',
  shadow: '#142F3D5C',
  scrim: '#73000000'
};

export const HMCL_DARK_THEME: HmclThemePalette = {
  id: 'hmcl_dark',
  name: '暗夜黑曜石',
  isDark: true,
  primary: '#5B93FF',
  primaryDark: '#3D78F0',
  primarySoft: '#2E5B93FF',
  onPrimary: '#FFFFFF',
  accent: '#7CB8FF',
  surfaceBg: '#0E1117',
  cardBg: '#171B23',
  surfaceNested: '#20252F',
  sidebarBg: '#12151C',
  navBg: '#14181F',
  textPrimary: '#EEF2F8',
  textSecondary: '#9AA5B8',
  textTertiary: '#6C778A',
  borderColor: '#262C38',
  divider: '#1F242E',
  success: '#3DD68C',
  successSoft: '#263DD68C',
  warning: '#FFB547',
  warningSoft: '#26FFB547',
  danger: '#FF6B6B',
  dangerSoft: '#26FF6B6B',
  heroStart: '#2C4FA8',
  heroEnd: '#1B2547',
  shadow: '#40000000',
  scrim: '#99000000'
};

export const HMCL_EMERALD_THEME: HmclThemePalette = {
  id: 'hmcl_emerald',
  name: '绿宝石青',
  isDark: false,
  primary: '#13855C',
  primaryDark: '#0D6646',
  primarySoft: '#1A13855C',
  onPrimary: '#FFFFFF',
  accent: '#2DBE8C',
  surfaceBg: '#F0F6F3',
  cardBg: '#FFFFFF',
  surfaceNested: '#EAF3EE',
  sidebarBg: '#E3F0E9',
  navBg: '#FFFFFF',
  textPrimary: '#11201A',
  textSecondary: '#506659',
  textTertiary: '#83958B',
  borderColor: '#DAE8E0',
  divider: '#E7F0EB',
  success: '#13855C',
  successSoft: '#1A13855C',
  warning: '#D9822B',
  warningSoft: '#1AD9822B',
  danger: '#D64545',
  dangerSoft: '#1AD64545',
  heroStart: '#0F7D57',
  heroEnd: '#2FBF95',
  shadow: '#1416503A',
  scrim: '#73000000'
};
