import { DownloadSourceType, IDownloadProvider } from './DownloadModels';

const OFFICIAL_MOJANG_ROOT: string = 'https://piston-meta.mojang.com';
const OFFICIAL_VERSION_MANIFEST_V2: string =
  'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json';
const OFFICIAL_ASSETS_ROOT: string = 'https://resources.download.minecraft.net';
const OFFICIAL_FABRIC_META_ROOT: string = 'https://meta.fabricmc.net';
const OFFICIAL_FORGE_MAVEN_ROOT: string = 'https://maven.minecraftforge.net';
const OFFICIAL_NEOFORGE_MAVEN_ROOT: string = 'https://maven.neoforged.net/releases';
const FORGE_MAVEN_GROUP_PATH: string = 'net/minecraftforge/forge';
const NEOFORGE_MAVEN_GROUP_PATH: string = 'net/neoforged/neoforge';
const LEGACY_NEOFORGE_MAVEN_GROUP_PATH: string = 'net/neoforged/forge';

const BMCLAPI_ROOT: string = 'https://bmclapi2.bangbang93.com';
const BMCLAPI_VERSION_MANIFEST_V2: string =
  'https://bmclapi2.bangbang93.com/mc/game/version_manifest_v2.json';
const BMCLAPI_ASSETS_ROOT: string = 'https://bmclapi2.bangbang93.com/assets';
const BMCLAPI_FABRIC_META_ROOT: string = 'https://bmclapi2.bangbang93.com/fabric-meta';

interface UrlRewriteRule {
  from: string;
  to: string;
}

/**
 * BMCLAPI URL rewrite table aligned with HMCL's BMCLAPIDownloadProvider.
 * Rules are matched on a URL boundary (end, '/', '?' or '#') so host names
 * such as "piston-meta.mojang.com.evil.example" are never rewritten.
 */
const BMCLAPI_REWRITE_RULES: UrlRewriteRule[] = [
  {
    from: 'https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json',
    to: BMCLAPI_ROOT + '/forge/promos'
  },
  {
    from: 'https://dl.liteloader.com/versions/versions.json',
    to: BMCLAPI_ROOT + '/maven/com/mumfrey/liteloader/versions.json'
  },
  { from: 'https://launchermeta.mojang.com', to: BMCLAPI_ROOT },
  { from: 'https://piston-meta.mojang.com', to: BMCLAPI_ROOT },
  { from: 'https://launcher.mojang.com', to: BMCLAPI_ROOT },
  { from: 'https://piston-data.mojang.com', to: BMCLAPI_ROOT },
  { from: 'https://resources.download.minecraft.net', to: BMCLAPI_ROOT + '/assets' },
  { from: 'https://libraries.minecraft.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://meta.fabricmc.net', to: BMCLAPI_ROOT + '/fabric-meta' },
  { from: 'https://maven.fabricmc.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://repo1.maven.org/maven2', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://repo.maven.apache.org/maven2', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://files.minecraftforge.net/maven', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://maven.minecraftforge.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://maven.neoforged.net/releases', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://maven.neoforged.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://meta.quiltmc.org', to: BMCLAPI_ROOT + '/quilt-meta' },
  { from: 'https://maven.quiltmc.org/repository/release', to: BMCLAPI_ROOT + '/maven' },
  { from: 'https://authlib-injector.yushi.moe', to: BMCLAPI_ROOT + '/mirrors/authlib-injector' },
  // Legacy manifests sometimes still use plain HTTP URLs. Mirror them as well.
  { from: 'http://launchermeta.mojang.com', to: BMCLAPI_ROOT },
  { from: 'http://piston-meta.mojang.com', to: BMCLAPI_ROOT },
  { from: 'http://launcher.mojang.com', to: BMCLAPI_ROOT },
  { from: 'http://piston-data.mojang.com', to: BMCLAPI_ROOT },
  { from: 'http://resources.download.minecraft.net', to: BMCLAPI_ROOT + '/assets' },
  { from: 'http://libraries.minecraft.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'http://meta.fabricmc.net', to: BMCLAPI_ROOT + '/fabric-meta' },
  { from: 'http://maven.fabricmc.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'http://files.minecraftforge.net/maven', to: BMCLAPI_ROOT + '/maven' },
  { from: 'http://maven.minecraftforge.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'http://maven.neoforged.net/releases', to: BMCLAPI_ROOT + '/maven' },
  { from: 'http://maven.neoforged.net', to: BMCLAPI_ROOT + '/maven' },
  { from: 'http://repo1.maven.org/maven2', to: BMCLAPI_ROOT + '/maven' }
];

/**
 * Normalized Forge/NeoForge coordinates shared by providers and installers.
 * shortVersion is the value shown in version lists (e.g. "47.2.0"), while
 * fullVersion is the Maven coordinate version used to build artifact URLs.
 */
export interface NormalizedLoaderVersion {
  fullVersion: string;
  shortVersion: string;
}

/**
 * Version normalization shared by download providers and loader installers.
 */
export class LoaderVersionNormalizer {
  private constructor() {
  }

  /**
   * Accepts both "47.2.0" and "1.20.1-47.2.0" (and the legacy Forge
   * "1.7.10-10.13.4.1614-1.7.10" Maven form).
   */
  public static normalizeForge(
    mcVersion: string,
    loaderVersion: string
  ): NormalizedLoaderVersion | undefined {
    const mc: string = mcVersion.trim();
    let loader: string = loaderVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc) ||
      !LoaderVersionNormalizer.isSafeToken(loader)) {
      return undefined;
    }
    const mcForgePrefix: string = mc + '-forge-';
    const mcPrefix: string = mc + '-';
    if (loader.startsWith('forge-')) {
      loader = loader.substring('forge-'.length);
    } else if (loader.startsWith(mcForgePrefix)) {
      loader = loader.substring(mcForgePrefix.length);
    } else if (loader.startsWith(mcPrefix)) {
      loader = loader.substring(mcPrefix.length);
    }
    const legacySuffix: string = '-' + mc;
    if (loader.length > legacySuffix.length && loader.endsWith(legacySuffix)) {
      loader = loader.substring(0, loader.length - legacySuffix.length);
    }
    loader = loader.trim();
    if (!LoaderVersionNormalizer.isSafeToken(loader)) {
      return undefined;
    }
    const normalized: NormalizedLoaderVersion = {
      fullVersion: mc + '-' + loader,
      shortVersion: loader
    };
    return normalized;
  }

  /**
   * Accepts BMCLAPI/official NeoForge spellings such as "21.1.172",
   * "neoforge-21.1.172", "1.20.1-47.1.106" and
   * "1.20.1-forge-47.1.106". Minecraft 1.20.1 uses the legacy
   * net.neoforged:forge coordinate with the "1.20.1-" prefix.
   */
  public static normalizeNeoForge(
    mcVersion: string,
    loaderVersion: string
  ): NormalizedLoaderVersion | undefined {
    const mc: string = mcVersion.trim();
    let loader: string = loaderVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc) ||
      !LoaderVersionNormalizer.isSafeToken(loader)) {
      return undefined;
    }
    if (loader.startsWith('neoforge-')) {
      loader = loader.substring('neoforge-'.length);
    }
    const legacyPrefix: string = mc + '-forge-';
    const mcPrefix: string = mc + '-';
    if (loader.startsWith(legacyPrefix)) {
      loader = loader.substring(legacyPrefix.length);
    } else if (loader.startsWith(mcPrefix)) {
      loader = loader.substring(mcPrefix.length);
    }
    loader = loader.trim();
    if (!LoaderVersionNormalizer.isSafeToken(loader)) {
      return undefined;
    }
    const fullVersion: string = mc === '1.20.1' ? mc + '-' + loader : loader;
    const normalized: NormalizedLoaderVersion = {
      fullVersion: fullVersion,
      shortVersion: loader
    };
    return normalized;
  }

  /**
   * Version tokens are restricted to characters that are safe in a Maven
   * path and in a version directory name. This also prevents path traversal
   * before any filesystem path is built from user-supplied versions.
   */
  public static isSafeToken(value: string): boolean {
    if (value.length === 0 || value.length > 128 ||
      value === '.' || value === '..') {
      return false;
    }
    for (let i = 0; i < value.length; i++) {
      const code: number = value.charCodeAt(i);
      const isDigit: boolean = code >= 48 && code <= 57;
      const isUpper: boolean = code >= 65 && code <= 90;
      const isLower: boolean = code >= 97 && code <= 122;
      const isAllowedPunctuation: boolean = code === 46 || code === 45 ||
        code === 95 || code === 43;
      if (!isDigit && !isUpper && !isLower && !isAllowedPunctuation) {
        return false;
      }
    }
    return true;
  }
}

/**
 * URL candidate builder. BMCLAPI returns a complete list in priority order;
 * official providers deliberately stay on official endpoints.
 */
class LoaderUrlBuilder {
  private constructor() {
  }

  public static forgeVersionListUrls(mcVersion: string, useMirror: boolean): string[] {
    const urls: string[] = [];
    const metadataUrl: string = OFFICIAL_FORGE_MAVEN_ROOT + '/' +
      FORGE_MAVEN_GROUP_PATH + '/maven-metadata.xml';
    if (useMirror) {
      LoaderUrlBuilder.appendUnique(
        urls,
        BMCLAPI_ROOT + '/forge/minecraft/' + encodeURIComponent(mcVersion)
      );
      LoaderUrlBuilder.appendUnique(
        urls,
        BMCLAPI_ROOT + '/maven/' + FORGE_MAVEN_GROUP_PATH + '/maven-metadata.xml'
      );
    }
    LoaderUrlBuilder.appendUnique(urls, metadataUrl);
    return urls;
  }

  public static forgeInstallerUrls(
    mcVersion: string,
    normalized: NormalizedLoaderVersion,
    useMirror: boolean
  ): string[] {
    const urls: string[] = [];
    const full: string = normalized.fullVersion;
    const relativePath: string = FORGE_MAVEN_GROUP_PATH + '/' + full + '/' +
      'forge-' + full + '-installer.jar';
    if (useMirror) {
      LoaderUrlBuilder.appendUnique(urls, BMCLAPI_ROOT + '/maven/' + relativePath);
      if (LoaderUrlBuilder.hasLegacyForgeSuffix(mcVersion) &&
        normalized.shortVersion.length > 0) {
        const legacyFull: string = mcVersion + '-' + normalized.shortVersion + '-' + mcVersion;
        if (legacyFull !== full) {
          LoaderUrlBuilder.appendUnique(
            urls,
            BMCLAPI_ROOT + '/maven/' + FORGE_MAVEN_GROUP_PATH + '/' + legacyFull + '/' +
              'forge-' + legacyFull + '-installer.jar'
          );
        }
      }
    }
    LoaderUrlBuilder.appendUnique(
      urls,
      OFFICIAL_FORGE_MAVEN_ROOT + '/' + relativePath
    );
    if (LoaderUrlBuilder.hasLegacyForgeSuffix(mcVersion) &&
      normalized.shortVersion.length > 0) {
      const legacyFull: string = mcVersion + '-' + normalized.shortVersion + '-' + mcVersion;
      if (legacyFull !== full) {
        LoaderUrlBuilder.appendUnique(
          urls,
          OFFICIAL_FORGE_MAVEN_ROOT + '/' + FORGE_MAVEN_GROUP_PATH + '/' + legacyFull + '/' +
            'forge-' + legacyFull + '-installer.jar'
        );
      }
    }
    return urls;
  }

  public static neoForgeVersionListUrls(mcVersion: string, useMirror: boolean): string[] {
    const urls: string[] = [];
    const groupPath: string = LoaderUrlBuilder.isLegacyNeoForge(mcVersion)
      ? LEGACY_NEOFORGE_MAVEN_GROUP_PATH
      : NEOFORGE_MAVEN_GROUP_PATH;
    if (useMirror) {
      LoaderUrlBuilder.appendUnique(
        urls,
        BMCLAPI_ROOT + '/neoforge/list/' + encodeURIComponent(mcVersion)
      );
      LoaderUrlBuilder.appendUnique(
        urls,
        BMCLAPI_ROOT + '/maven/' + groupPath + '/maven-metadata.xml'
      );
    }
    LoaderUrlBuilder.appendUnique(
      urls,
      OFFICIAL_NEOFORGE_MAVEN_ROOT + '/' + groupPath + '/maven-metadata.xml'
    );
    return urls;
  }

  public static neoForgeInstallerUrls(
    mcVersion: string,
    normalized: NormalizedLoaderVersion,
    useMirror: boolean
  ): string[] {
    const urls: string[] = [];
    const legacy: boolean = LoaderUrlBuilder.isLegacyNeoForge(mcVersion);
    const groupPath: string = legacy
      ? LEGACY_NEOFORGE_MAVEN_GROUP_PATH
      : NEOFORGE_MAVEN_GROUP_PATH;
    const artifact: string = legacy ? 'forge' : 'neoforge';
    const full: string = normalized.fullVersion;
    const relativePath: string = groupPath + '/' + full + '/' +
      artifact + '-' + full + '-installer.jar';
    if (useMirror) {
      LoaderUrlBuilder.appendUnique(urls, BMCLAPI_ROOT + '/maven/' + relativePath);
    }
    LoaderUrlBuilder.appendUnique(
      urls,
      OFFICIAL_NEOFORGE_MAVEN_ROOT + '/' + relativePath
    );
    return urls;
  }

  private static isLegacyNeoForge(mcVersion: string): boolean {
    return mcVersion === '1.20.1';
  }

  private static hasLegacyForgeSuffix(mcVersion: string): boolean {
    return mcVersion === '1.8' || mcVersion.startsWith('1.7.') ||
      mcVersion.startsWith('1.8.');
  }

  private static appendUnique(urls: string[], url: string): void {
    if (url.length > 0 && urls.indexOf(url) < 0) {
      urls.push(url);
    }
  }
}

/**
 * Official Mojang / Fabric endpoints. URLs are returned unchanged.
 */
export class OfficialDownloadProvider implements IDownloadProvider {
  public getSourceType(): DownloadSourceType {
    return DownloadSourceType.OFFICIAL;
  }

  public getVersionManifestUrl(): string {
    return OFFICIAL_VERSION_MANIFEST_V2;
  }

  public rewriteUrl(originalUrl: string): string {
    return originalUrl;
  }

  public getAssetObjectUrl(sha1: string): string {
    const hash: string = OfficialDownloadProvider.normalizeAssetHash(sha1);
    return `${OFFICIAL_ASSETS_ROOT}/${hash.substring(0, 2)}/${hash}`;
  }

  public getFabricMetaBaseUrl(): string {
    return OFFICIAL_FABRIC_META_ROOT;
  }

  public getForgeVersionListUrls(mcVersion: string): string[] {
    const mc: string = mcVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc)) {
      return [];
    }
    return LoaderUrlBuilder.forgeVersionListUrls(mc, false);
  }

  public getForgeInstallerUrls(mcVersion: string, loaderVersion: string): string[] {
    const normalized: NormalizedLoaderVersion | undefined =
      LoaderVersionNormalizer.normalizeForge(mcVersion, loaderVersion);
    if (normalized === undefined) {
      return [];
    }
    return LoaderUrlBuilder.forgeInstallerUrls(mcVersion.trim(), normalized, false);
  }

  public getNeoForgeVersionListUrls(mcVersion: string): string[] {
    const mc: string = mcVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc)) {
      return [];
    }
    return LoaderUrlBuilder.neoForgeVersionListUrls(mc, false);
  }

  public getNeoForgeInstallerUrls(mcVersion: string, loaderVersion: string): string[] {
    const normalized: NormalizedLoaderVersion | undefined =
      LoaderVersionNormalizer.normalizeNeoForge(mcVersion, loaderVersion);
    if (normalized === undefined) {
      return [];
    }
    return LoaderUrlBuilder.neoForgeInstallerUrls(mcVersion.trim(), normalized, false);
  }

  private static normalizeAssetHash(sha1: string): string {
    const hash: string = sha1.trim().toLowerCase();
    if (hash.length < 2) {
      throw new Error(`Invalid SHA-1 hash for asset URL: "${sha1}"`);
    }
    return hash;
  }
}

/**
 * BMCLAPI mirror download provider (https://bmclapi2.bangbang93.com).
 */
export class BmclapiDownloadProvider implements IDownloadProvider {
  public getSourceType(): DownloadSourceType {
    return DownloadSourceType.BMCLAPI;
  }

  public getVersionManifestUrl(): string {
    return BMCLAPI_VERSION_MANIFEST_V2;
  }

  public rewriteUrl(originalUrl: string): string {
    const trimmed: string = originalUrl.trim();
    if (trimmed.length === 0) {
      return originalUrl;
    }
    // Never rewrite URLs that already point at BMCLAPI or another third-party
    // host that is not in the rule table (e.g. Modrinth API / CDN).
    if (BmclapiDownloadProvider.matchesBoundary(trimmed, BMCLAPI_ROOT)) {
      return originalUrl;
    }
    for (const rule of BMCLAPI_REWRITE_RULES) {
      if (BmclapiDownloadProvider.matchesBoundary(trimmed, rule.from)) {
        return rule.to + trimmed.substring(rule.from.length);
      }
    }
    return originalUrl;
  }

  public getAssetObjectUrl(sha1: string): string {
    const hash: string = sha1.trim().toLowerCase();
    if (hash.length < 2) {
      throw new Error(`Invalid SHA-1 hash for asset URL: "${sha1}"`);
    }
    return `${BMCLAPI_ASSETS_ROOT}/${hash.substring(0, 2)}/${hash}`;
  }

  public getFabricMetaBaseUrl(): string {
    return BMCLAPI_FABRIC_META_ROOT;
  }

  public getForgeVersionListUrls(mcVersion: string): string[] {
    const mc: string = mcVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc)) {
      return [];
    }
    return LoaderUrlBuilder.forgeVersionListUrls(mc, true);
  }

  public getForgeInstallerUrls(mcVersion: string, loaderVersion: string): string[] {
    const normalized: NormalizedLoaderVersion | undefined =
      LoaderVersionNormalizer.normalizeForge(mcVersion, loaderVersion);
    if (normalized === undefined) {
      return [];
    }
    return LoaderUrlBuilder.forgeInstallerUrls(mcVersion.trim(), normalized, true);
  }

  public getNeoForgeVersionListUrls(mcVersion: string): string[] {
    const mc: string = mcVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc)) {
      return [];
    }
    return LoaderUrlBuilder.neoForgeVersionListUrls(mc, true);
  }

  public getNeoForgeInstallerUrls(mcVersion: string, loaderVersion: string): string[] {
    const normalized: NormalizedLoaderVersion | undefined =
      LoaderVersionNormalizer.normalizeNeoForge(mcVersion, loaderVersion);
    if (normalized === undefined) {
      return [];
    }
    return LoaderUrlBuilder.neoForgeInstallerUrls(mcVersion.trim(), normalized, true);
  }

  private static matchesBoundary(url: string, prefix: string): boolean {
    if (!url.startsWith(prefix)) {
      return false;
    }
    if (url.length === prefix.length) {
      return true;
    }
    const next: string = url.charAt(prefix.length);
    return next === '/' || next === '?' || next === '#';
  }
}

/**
 * Factory for selecting a download provider from the launcher settings.
 */
export class DownloadProviderFactory {
  private constructor() {
  }

  public static create(type: DownloadSourceType): IDownloadProvider {
    if (type === DownloadSourceType.BMCLAPI) {
      return new BmclapiDownloadProvider();
    }
    return new OfficialDownloadProvider();
  }

  /**
   * Parse a string setting value. Unrecognised values fall back to official.
   */
  public static createFromString(value: string): IDownloadProvider {
    const normalized: string = value.trim().toLowerCase();
    if (normalized === DownloadSourceType.BMCLAPI) {
      return new BmclapiDownloadProvider();
    }
    return new OfficialDownloadProvider();
  }

  public static getSupportedSources(): DownloadSourceType[] {
    const sources: DownloadSourceType[] = [];
    sources.push(DownloadSourceType.OFFICIAL);
    sources.push(DownloadSourceType.BMCLAPI);
    return sources;
  }

  public static getOfficialRoot(): string {
    return OFFICIAL_MOJANG_ROOT;
  }

  public static getBmclapiRoot(): string {
    return BMCLAPI_ROOT;
  }
}
