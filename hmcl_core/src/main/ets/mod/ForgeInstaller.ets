import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  CancellationToken,
  CoreError,
  CoreResult,
  ProgressListener,
  ResultFactory
} from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import { GameInstallTask } from '../download/GameInstallTask';
import { DownloadScheduler } from '../download/DownloadScheduler';
import {
  DownloadBatchReport,
  DownloadOptions,
  DownloadTaskItem,
  IDownloadProvider,
  IDownloadScheduler
} from '../download/DownloadModels';
import {
  LoaderVersionNormalizer,
  NormalizedLoaderVersion
} from '../download/DownloadProvider';
import { ArtifactDownloadInfo, LibraryEntry } from '../game/GameModels';
import { ZipMetadataReader } from './ZipMetadataReader';

const DEFAULT_TIMEOUT_MS: number = 30000;
const LOADER_USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; Forge/NeoForge Installer)';
const FORGE_MAVEN_BASE_URL: string = 'https://maven.minecraftforge.net/';
const NEOFORGE_MAVEN_BASE_URL: string = 'https://maven.neoforged.net/releases/';
const INSTALLER_JAR_NAME: string = 'installer.jar';
const INSTALL_PROFILE_NAME: string = 'install_profile.json';
const VERSION_JSON_ENTRY_NAME: string = 'version.json';
const INSTALL_PROFILE_MISSING: string = 'INSTALL_PROFILE_MISSING';
const LOADER_INSTALL_OPTIONS: DownloadOptions = {
  maxConcurrency: 4,
  maxRetries: 2,
  timeoutMs: DEFAULT_TIMEOUT_MS,
  verifySha1: true
};

export interface ForgeLoaderInfo {
  version: string;
  stable?: boolean;
}

export interface ForgeInstallReport {
  versionId: string;
  minecraftVersion: string;
  loaderVersion: string;
  versionDir: string;
  jsonPath: string;
  totalLibraries: number;
  succeededFiles: number;
  skippedFiles: number;
  failedItems: DownloadTaskItem[];
}

interface RawLoaderVersionJson {
  id?: string;
  inheritsFrom?: string;
  type?: string;
  mainClass?: string;
  libraries?: LibraryEntry[];
}

interface RawLoaderInstallProfile {
  json?: string;
  libraries?: LibraryEntry[];
  versionInfo?: RawLoaderVersionJson;
}

interface RawBmclapiForgeEntry {
  version?: string;
  mcversion?: string;
  build?: number;
}

interface RawBmclapiNeoForgeEntry {
  version?: string;
  rawVersion?: string;
  mcversion?: string;
  installerPath?: string;
}

interface LoaderHttpResult {
  completed: boolean;
  status: number;
  body: string;
  errorMessage: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Shared Forge/NeoForge installation engine. Both public installer classes
 * delegate here; the boolean flag only selects URL and metadata namespace.
 */
export class LoaderInstallerCore {
  private readonly minecraftDir: string;
  private readonly provider: IDownloadProvider;
  private readonly scheduler: IDownloadScheduler;
  private readonly neoForge: boolean;
  private readonly loaderName: string;
  private readonly displayName: string;

  public constructor(
    minecraftDir: string,
    provider: IDownloadProvider,
    scheduler: IDownloadScheduler | undefined,
    neoForge: boolean
  ) {
    const trimmedDir: string = minecraftDir.trim();
    this.minecraftDir = trimmedDir.length > 0 ? PathUtils.normalize(trimmedDir) : '.';
    this.provider = provider;
    this.scheduler = scheduler !== undefined ? scheduler : new DownloadScheduler();
    this.neoForge = neoForge;
    this.loaderName = neoForge ? 'neoforge' : 'forge';
    this.displayName = neoForge ? 'NeoForge' : 'Forge';
  }

  public async listVersions(mcVersion: string): Promise<CoreResult<string[]>> {
    const mc: string = mcVersion.trim();
    if (!LoaderVersionNormalizer.isSafeToken(mc)) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_MC_VERSION'),
        `Minecraft 版本非法: ${mcVersion}`
      );
    }
    const providerUrls: string[] = this.neoForge
      ? this.provider.getNeoForgeVersionListUrls(mc)
      : this.provider.getForgeVersionListUrls(mc);
    const urls: string[] = LoaderInstallerCore.collectUrls(providerUrls);
    if (urls.length === 0) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_LIST_URL'),
        `${this.displayName} 版本列表地址为空`
      );
    }
    const errors: string[] = [];
    let sawEmptySuccess: boolean = false;
    for (const url of urls) {
      const httpResult: LoaderHttpResult = await this.httpGet(url);
      if (!httpResult.completed) {
        errors.push(`${url}: ${httpResult.errorMessage}`);
        continue;
      }
      if (httpResult.status < 200 || httpResult.status >= 300) {
        errors.push(`${url}: HTTP ${httpResult.status}`);
        continue;
      }
      const parsed: CoreResult<string[]> =
        this.parseVersionListBody(mc, httpResult.body);
      if (!parsed.ok || parsed.data === undefined) {
        let failureText: string = '响应格式无效';
        if (parsed.error !== undefined) {
          failureText = parsed.error.message;
          if (parsed.error.detail !== undefined && parsed.error.detail.length > 0) {
            failureText += ' (' + parsed.error.detail + ')';
          }
        }
        errors.push(`${url}: ${failureText}`);
        continue;
      }
      if (parsed.data.length > 0) {
        return ResultFactory.success<string[]>(parsed.data);
      }
      sawEmptySuccess = true;
      errors.push(`${url}: 没有与 Minecraft ${mc} 匹配的版本`);
    }
    if (sawEmptySuccess) {
      return ResultFactory.success<string[]>([]);
    }
    let detail: string = '';
    for (let i = 0; i < errors.length; i++) {
      if (i > 0) {
        detail += '; ';
      }
      detail += errors[i];
    }
    HmclLogger.getInstance().warn(
      'LoaderInstaller',
      `获取 ${this.displayName} ${mc} 版本列表失败: ${detail}`
    );
    return ResultFactory.failure<string[]>(
      this.code('VERSION_LIST_FAILED'),
      `获取 ${this.displayName} 版本列表失败: ${mc}`,
      detail
    );
  }

  public getDefaultVersionId(mcVersion: string, loaderVersion: string): string {
    const mc: string = mcVersion.trim();
    const normalized: NormalizedLoaderVersion | undefined = this.neoForge
      ? LoaderVersionNormalizer.normalizeNeoForge(mc, loaderVersion)
      : LoaderVersionNormalizer.normalizeForge(mc, loaderVersion);
    const loader: string = normalized !== undefined
      ? normalized.shortVersion
      : loaderVersion.trim();
    return mc + '-' + this.loaderName + '-' + loader;
  }

  public async install(
    mcVersion: string,
    loaderVersion: string,
    customVersionId?: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<ForgeInstallReport>> {
    try {
      return await this.installInternal(
        mcVersion, loaderVersion, customVersionId, token, onProgress);
    } catch (error) {
      const message: string =
        `安装 ${this.displayName} 时发生异常: ${LoaderInstallerCore.describeError(error as Object)}`;
      HmclLogger.getInstance().error('LoaderInstaller', message);
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INSTALL_EXCEPTION'), message,
        LoaderInstallerCore.describeError(error as Object));
    }
  }

  // ---------------------------------------------------------------------------
  // Installation
  // ---------------------------------------------------------------------------

  private async installInternal(
    mcVersion: string,
    loaderVersion: string,
    customVersionId: string | undefined,
    token: CancellationToken | undefined,
    onProgress: ProgressListener | undefined
  ): Promise<CoreResult<ForgeInstallReport>> {
    const mc: string = mcVersion.trim();
    const requestedLoader: string = loaderVersion.trim();
    const normalized: NormalizedLoaderVersion | undefined = this.neoForge
      ? LoaderVersionNormalizer.normalizeNeoForge(mc, requestedLoader)
      : LoaderVersionNormalizer.normalizeForge(mc, requestedLoader);
    if (normalized === undefined) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INVALID_INPUT'),
        `Minecraft 版本或 ${this.displayName} Loader 版本非法: "${mcVersion}" / "${loaderVersion}"`
      );
    }
    const loader: string = normalized.shortVersion;
    let versionId: string = (customVersionId !== undefined &&
      customVersionId.trim().length > 0)
      ? customVersionId.trim()
      : this.getDefaultVersionId(mc, loader);
    if (!GameInstallTask.isSafeVersionId(versionId)) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INVALID_VERSION_ID'),
        `${this.displayName} 版本 ID 非法: ${versionId}`);
    }
    if (versionId === mc) {
      versionId = this.getDefaultVersionId(mc, loader);
    }

    // The vanilla version must already be installed. Both the JSON and the
    // client JAR are required because loader versions inherit from it.
    const baseVersionDir: string = PathUtils.join(this.minecraftDir, 'versions', mc);
    const baseJsonPath: string = PathUtils.join(baseVersionDir, mc + '.json');
    const baseJarPath: string = PathUtils.join(baseVersionDir, mc + '.jar');
    if (!FileSystemHelper.isFileSync(baseJsonPath) ||
      !FileSystemHelper.isFileSync(baseJarPath)) {
      return ResultFactory.failure<ForgeInstallReport>(
        'BASE_VERSION_MISSING',
        `未找到已安装的原版 Minecraft ${mc}，请先安装原版基础版本`,
        `需要 ${baseJsonPath} 和 ${baseJarPath}`);
    }
    if (token !== undefined && token.isCancelled()) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('CANCELLED'), '安装已取消');
    }

    const versionDir: string = PathUtils.join(this.minecraftDir, 'versions', versionId);
    const jsonPath: string = PathUtils.join(versionDir, versionId + '.json');
    const installerPath: string = PathUtils.join(versionDir, INSTALLER_JAR_NAME);
    const installProfilePath: string = PathUtils.join(versionDir, INSTALL_PROFILE_NAME);
    const librariesDir: string = PathUtils.join(this.minecraftDir, 'libraries');
    const dirs: string[] = [
      PathUtils.join(this.minecraftDir, 'versions'),
      versionDir,
      librariesDir
    ];
    for (const dir of dirs) {
      const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(dir);
      if (!dirResult.ok) {
        return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
          dirResult,
          this.code('MKDIR_FAILED'),
          `无法创建 ${this.displayName} 安装目录: ${dir}`);
      }
    }

    // 1. Download the installer JAR through the scheduler so retries, timeout,
    //    cancellation and fallback URL behavior are identical to other loaders.
    const providerUrls: string[] = this.neoForge
      ? this.provider.getNeoForgeInstallerUrls(mc, loader)
      : this.provider.getForgeInstallerUrls(mc, loader);
    const installerUrls: string[] = LoaderInstallerCore.collectUrls(providerUrls);
    if (installerUrls.length === 0) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INVALID_INSTALLER_URL'),
        `无法生成 ${this.displayName} ${loader} (Minecraft ${mc}) 安装器下载地址`);
    }
    const installerTask: DownloadTaskItem = {
      id: this.loaderName + '-installer:' + versionId,
      url: installerUrls[0],
      destinationPath: installerPath
    };
    if (installerUrls.length > 1) {
      const fallbackUrls: string[] = [];
      for (let i = 1; i < installerUrls.length; i++) {
        fallbackUrls.push(installerUrls[i]);
      }
      installerTask.fallbackUrls = fallbackUrls;
    }
    const downloadOptions: DownloadOptions = this.createDownloadOptions();
    const installerDownload: CoreResult<string> = await this.scheduler.downloadFile(
      installerTask, downloadOptions, token, onProgress);
    if (!installerDownload.ok) {
      return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
        installerDownload,
        this.code('INSTALLER_DOWNLOAD_FAILED'),
        `下载 ${this.displayName} 安装器失败: ${versionId}`);
    }
    if (!FileSystemHelper.isFileSync(installerPath)) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INSTALLER_MISSING'),
        `${this.displayName} 安装器不存在: ${installerPath}`);
    }
    if (token !== undefined && token.isCancelled()) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('CANCELLED'), '安装已取消');
    }

    // 2. Read installer metadata directly from the JAR.
    const entriesResult: CoreResult<string[]> =
      await ZipMetadataReader.listEntries(installerPath);
    if (!entriesResult.ok || entriesResult.data === undefined) {
      return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
        entriesResult,
        this.code('INSTALLER_READ_FAILED'),
        `无法读取 ${this.displayName} 安装器: ${installerPath}`);
    }
    const entries: string[] = entriesResult.data;

    const profileRead: CoreResult<string | undefined> =
      await ZipMetadataReader.readEntryText(installerPath, INSTALL_PROFILE_NAME);
    if (!profileRead.ok) {
      return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
        profileRead,
        this.code('INSTALL_PROFILE_READ_FAILED'),
        `读取 ${this.displayName} install_profile.json 失败: ${installerPath}`);
    }
    if (profileRead.data === undefined) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INSTALL_PROFILE_MISSING'),
        `${this.displayName} 安装器缺少 install_profile.json: ${installerPath}`);
    }
    const profileText: string = profileRead.data;
    let profile: RawLoaderInstallProfile;
    try {
      profile = JSON.parse(profileText) as RawLoaderInstallProfile;
    } catch (error) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INVALID_INSTALL_PROFILE'),
        `${this.displayName} install_profile.json 不是有效 JSON`,
        LoaderInstallerCore.describeError(error as Object));
    }
    if (profile === undefined || profile === null || Array.isArray(profile)) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('INVALID_INSTALL_PROFILE'),
        `${this.displayName} install_profile.json 内容为空或格式无效`);
    }

    const versionResult: CoreResult<RawLoaderVersionJson | undefined> =
      await this.readInstallerVersionProfile(
        installerPath, profile, requestedLoader);
    if (!versionResult.ok || versionResult.data === undefined) {
      return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
        versionResult,
        this.code('VERSION_JSON_MISSING'),
        `${this.displayName} 安装器缺少可用的 version.json（或 install_profile.versionInfo）`);
    }
    const versionJson: RawLoaderVersionJson = versionResult.data;
    versionJson.id = versionId;
    versionJson.inheritsFrom = mc;

    // 3. Extract every embedded maven/ entry into <minecraftDir>/libraries.
    const embeddedResult: CoreResult<number> = await this.extractEmbeddedMaven(
      installerPath, entries, librariesDir, token);
    if (!embeddedResult.ok || embeddedResult.data === undefined) {
      return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
        embeddedResult,
        this.code('EMBEDDED_MAVEN_EXTRACT_FAILED'),
        `释放 ${this.displayName} 安装器内嵌依赖库失败`);
    }
    const embeddedCount: number = embeddedResult.data;

    // 4. Build the deduplicated library plan from version.json plus the
    //    supplemental install_profile.json libraries.
    const libraryTasks: DownloadTaskItem[] = this.buildLibraryTasks(
      versionJson.libraries, profile.libraries, librariesDir);
    let succeededFiles: number = 0;
    let skippedFiles: number = 0;
    let failedItems: DownloadTaskItem[] = [];
    if (libraryTasks.length > 0) {
      if (token !== undefined && token.isCancelled()) {
        return ResultFactory.failure<ForgeInstallReport>(
          this.code('CANCELLED'), '安装已取消');
      }
      const batchResult: CoreResult<DownloadBatchReport> =
        await this.scheduler.downloadBatch(
          this.loaderName + '-install-' + versionId,
          `安装 ${this.displayName} ${loader} (Minecraft ${mc})`,
          libraryTasks,
          downloadOptions,
          token,
          onProgress
        );
      if (!batchResult.ok || batchResult.data === undefined) {
        return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
          batchResult,
          this.code('LIBRARIES_FAILED'),
          `下载 ${this.displayName} 依赖库失败: ${versionId}`);
      }
      succeededFiles = batchResult.data.succeededFiles;
      skippedFiles = batchResult.data.skippedFiles;
      failedItems = batchResult.data.failedItems;
    }
    if (token !== undefined && token.isCancelled()) {
      return ResultFactory.failure<ForgeInstallReport>(
        this.code('CANCELLED'), '安装已取消');
    }

    // 5. Publish metadata only after library installation has finished.
    const metadataResult: CoreResult<boolean> = await this.writeMetadataFiles(
      jsonPath, installProfilePath, JSON.stringify(versionJson), profileText);
    if (!metadataResult.ok) {
      return LoaderInstallerCore.copyFailure<ForgeInstallReport>(
        metadataResult,
        this.code('METADATA_COMMIT_FAILED'),
        `写入 ${this.displayName} 版本元数据失败: ${jsonPath}`);
    }

    const report: ForgeInstallReport = {
      versionId: versionId,
      minecraftVersion: mc,
      loaderVersion: loader,
      versionDir: versionDir,
      jsonPath: jsonPath,
      totalLibraries: libraryTasks.length,
      succeededFiles: succeededFiles,
      skippedFiles: skippedFiles,
      failedItems: failedItems
    };
    if (failedItems.length > 0) {
      HmclLogger.getInstance().warn(
        'LoaderInstaller',
        `${this.displayName} ${loader} 安装到 ${versionId} 完成，但有 ${failedItems.length} 个依赖库失败`);
    } else {
      HmclLogger.getInstance().info(
        'LoaderInstaller',
        `${this.displayName} ${loader} 已安装到 ${versionId}: 依赖 ${libraryTasks.length}, 成功 ${succeededFiles}, 跳过 ${skippedFiles}, 内嵌 maven ${embeddedCount}`);
    }
    return ResultFactory.success<ForgeInstallReport>(report);
  }

  // ---------------------------------------------------------------------------
  // List parsing
  // ---------------------------------------------------------------------------

  private parseVersionListBody(mc: string, rawBody: string): CoreResult<string[]> {
    const body: string = LoaderInstallerCore.stripBom(rawBody).trim();
    if (body.length === 0) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_RESPONSE'), '版本列表响应为空');
    }
    if (body.startsWith('[')) {
      return this.neoForge
        ? this.parseNeoForgeJsonList(mc, body)
        : this.parseForgeJsonList(mc, body);
    }
    if (body.startsWith('<')) {
      return this.parseMavenMetadataList(mc, body);
    }
    return ResultFactory.failure<string[]>(
      this.code('INVALID_RESPONSE'), '版本列表响应格式无法识别');
  }

  private parseForgeJsonList(mc: string, body: string): CoreResult<string[]> {
    let raw: RawBmclapiForgeEntry[];
    try {
      raw = JSON.parse(body) as RawBmclapiForgeEntry[];
    } catch (error) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_RESPONSE'), 'Forge 版本列表不是有效 JSON',
        LoaderInstallerCore.describeError(error as Object));
    }
    if (!Array.isArray(raw)) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_RESPONSE'), 'Forge 版本列表格式无效');
    }
    const versions: string[] = [];
    for (const entry of raw) {
      if (entry === undefined || entry === null) {
        continue;
      }
      if (entry.mcversion !== undefined &&
        typeof entry.mcversion === 'string' &&
        entry.mcversion.trim().length > 0 &&
        entry.mcversion.trim() !== mc) {
        continue;
      }
      if (typeof entry.version !== 'string') {
        continue;
      }
      const normalized: NormalizedLoaderVersion | undefined =
        LoaderVersionNormalizer.normalizeForge(mc, entry.version);
      if (normalized === undefined) {
        continue;
      }
      LoaderInstallerCore.appendUnique(versions, normalized.shortVersion);
    }
    LoaderInstallerCore.sortVersionsDescending(versions);
    return ResultFactory.success<string[]>(versions);
  }

  private parseNeoForgeJsonList(mc: string, body: string): CoreResult<string[]> {
    let raw: RawBmclapiNeoForgeEntry[];
    try {
      raw = JSON.parse(body) as RawBmclapiNeoForgeEntry[];
    } catch (error) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_RESPONSE'), 'NeoForge 版本列表不是有效 JSON',
        LoaderInstallerCore.describeError(error as Object));
    }
    if (!Array.isArray(raw)) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_RESPONSE'), 'NeoForge 版本列表格式无效');
    }
    const versions: string[] = [];
    for (const entry of raw) {
      if (entry === undefined || entry === null) {
        continue;
      }
      if (entry.mcversion !== undefined &&
        typeof entry.mcversion === 'string' &&
        entry.mcversion.trim().length > 0 &&
        entry.mcversion.trim() !== mc) {
        continue;
      }
      let value: string = '';
      if (typeof entry.version === 'string' && entry.version.trim().length > 0) {
        value = entry.version.trim();
      } else if (typeof entry.rawVersion === 'string' &&
        entry.rawVersion.trim().length > 0) {
        value = entry.rawVersion.trim();
      }
      if (value.length === 0) {
        continue;
      }
      const normalized: NormalizedLoaderVersion | undefined =
        LoaderVersionNormalizer.normalizeNeoForge(mc, value);
      if (normalized === undefined ||
        !LoaderInstallerCore.isNeoForgeCompatible(mc, normalized.shortVersion)) {
        continue;
      }
      LoaderInstallerCore.appendUnique(versions, normalized.shortVersion);
    }
    LoaderInstallerCore.sortVersionsDescending(versions);
    return ResultFactory.success<string[]>(versions);
  }

  private parseMavenMetadataList(mc: string, body: string): CoreResult<string[]> {
    const rawVersions: string[] = LoaderInstallerCore.extractXmlVersions(body);
    if (rawVersions.length === 0) {
      return ResultFactory.failure<string[]>(
        this.code('INVALID_RESPONSE'),
        'maven-metadata.xml 中缺少 version 条目');
    }
    const versions: string[] = [];
    for (const raw of rawVersions) {
      let normalized: NormalizedLoaderVersion | undefined = undefined;
      if (this.neoForge) {
        if (mc === '1.20.1' && !raw.startsWith(mc + '-')) {
          continue;
        }
        normalized = LoaderVersionNormalizer.normalizeNeoForge(mc, raw);
        if (normalized === undefined ||
          !LoaderInstallerCore.isNeoForgeCompatible(mc, normalized.shortVersion)) {
          continue;
        }
      } else {
        if (!raw.startsWith(mc + '-')) {
          continue;
        }
        normalized = LoaderVersionNormalizer.normalizeForge(mc, raw);
        if (normalized === undefined) {
          continue;
        }
      }
      LoaderInstallerCore.appendUnique(versions, normalized.shortVersion);
    }
    LoaderInstallerCore.sortVersionsDescending(versions);
    return ResultFactory.success<string[]>(versions);
  }

  private static isNeoForgeCompatible(mc: string, loaderVersion: string): boolean {
    if (mc === '1.20.1') {
      return true;
    }
    if (mc.startsWith('1.')) {
      const parts: string[] = mc.split('.');
      if (parts.length >= 3) {
        return loaderVersion.startsWith(parts[1] + '.' + parts[2] + '.');
      }
      if (parts.length === 2) {
        return loaderVersion.startsWith(parts[1] + '.0.');
      }
      return false;
    }
    // Year-based Minecraft versions (for example 26.2) use NeoForge
    // versions prefixed by the full Minecraft version and then the build.
    return loaderVersion.startsWith(mc + '.');
  }

  private static extractXmlVersions(xml: string): string[] {
    const versions: string[] = [];
    const openTag: string = '<version>';
    const closeTag: string = '</version>';
    let position: number = 0;
    while (position < xml.length) {
      const openIndex: number = xml.indexOf(openTag, position);
      if (openIndex < 0) {
        break;
      }
      const contentStart: number = openIndex + openTag.length;
      const closeIndex: number = xml.indexOf(closeTag, contentStart);
      if (closeIndex < 0) {
        break;
      }
      let value: string = xml.substring(contentStart, closeIndex).trim();
      if (value.startsWith('<![CDATA[') && value.endsWith(']]>')) {
        value = value.substring(9, value.length - 3).trim();
      }
      if (value.length > 0) {
        versions.push(value);
      }
      position = closeIndex + closeTag.length;
    }
    return versions;
  }

  private static sortVersionsDescending(versions: string[]): void {
    versions.sort((left: string, right: string): number => {
      return LoaderInstallerCore.compareVersionStrings(right, left);
    });
  }

  private static compareVersionStrings(left: string, right: string): number {
    const a: string[] = LoaderInstallerCore.tokenizeVersion(left.toLowerCase());
    const b: string[] = LoaderInstallerCore.tokenizeVersion(right.toLowerCase());
    const maximum: number = Math.max(a.length, b.length);
    for (let i = 0; i < maximum; i++) {
      if (i >= a.length) {
        return b[i].charAt(0) >= '0' && b[i].charAt(0) <= '9' ? -1 : 1;
      }
      if (i >= b.length) {
        return a[i].charAt(0) >= '0' && a[i].charAt(0) <= '9' ? 1 : -1;
      }
      const aToken: string = a[i];
      const bToken: string = b[i];
      const aDigit: boolean = LoaderInstallerCore.isNumericToken(aToken);
      const bDigit: boolean = LoaderInstallerCore.isNumericToken(bToken);
      if (aDigit && bDigit) {
        const aNumber: string = LoaderInstallerCore.trimLeadingZeros(aToken);
        const bNumber: string = LoaderInstallerCore.trimLeadingZeros(bToken);
        if (aNumber.length !== bNumber.length) {
          return aNumber.length > bNumber.length ? 1 : -1;
        }
        if (aNumber !== bNumber) {
          return aNumber > bNumber ? 1 : -1;
        }
      } else if (!aDigit && !bDigit) {
        if (aToken !== bToken) {
          return aToken > bToken ? 1 : -1;
        }
      } else if (aToken !== bToken) {
        return aToken > bToken ? 1 : -1;
      }
    }
    return 0;
  }

  private static tokenizeVersion(value: string): string[] {
    const tokens: string[] = [];
    let current: string = '';
    let currentNumeric: boolean = false;
    for (let i = 0; i < value.length; i++) {
      const ch: string = value.charAt(i);
      const numeric: boolean = ch >= '0' && ch <= '9';
      if (current.length > 0 && numeric !== currentNumeric) {
        tokens.push(current);
        current = '';
      }
      current += ch;
      currentNumeric = numeric;
    }
    if (current.length > 0) {
      tokens.push(current);
    }
    return tokens;
  }

  private static isNumericToken(token: string): boolean {
    if (token.length === 0) {
      return false;
    }
    const first: string = token.charAt(0);
    return first >= '0' && first <= '9';
  }

  private static trimLeadingZeros(value: string): string {
    let index: number = 0;
    while (index < value.length - 1 && value.charAt(index) === '0') {
      index++;
    }
    return value.substring(index);
  }

  // ---------------------------------------------------------------------------
  // JAR metadata and embedded maven/
  // ---------------------------------------------------------------------------

  private async readInstallerVersionProfile(
    installerPath: string,
    profile: RawLoaderInstallProfile,
    requestedLoader: string
  ): Promise<CoreResult<RawLoaderVersionJson | undefined>> {
    const topLevel: CoreResult<string | undefined> =
      await ZipMetadataReader.readEntryText(installerPath, VERSION_JSON_ENTRY_NAME);
    if (!topLevel.ok) {
      return LoaderInstallerCore.copyFailure<RawLoaderVersionJson | undefined>(
        topLevel,
        this.code('VERSION_JSON_READ_FAILED'),
        `读取 ${this.displayName} version.json 失败`);
    }
    if (topLevel.data !== undefined && topLevel.data.trim().length > 0) {
      return LoaderInstallerCore.wrapOptional(await this.parseVersionJsonText(topLevel.data));
    }
    if (profile.json !== undefined && typeof profile.json === 'string') {
      let entryName: string = profile.json.trim();
      while (entryName.startsWith('/')) {
        entryName = entryName.substring(1);
      }
      if (entryName.length > 0 && entryName.indexOf('\\') < 0 &&
        !PathUtils.hasParentTraversal(entryName)) {
        const fromProfile: CoreResult<string | undefined> =
          await ZipMetadataReader.readEntryText(installerPath, entryName);
        if (!fromProfile.ok) {
          return LoaderInstallerCore.copyFailure<RawLoaderVersionJson | undefined>(
            fromProfile,
            this.code('VERSION_JSON_READ_FAILED'),
            `读取 ${this.displayName} ${entryName} 失败`);
        }
        if (fromProfile.data !== undefined && fromProfile.data.trim().length > 0) {
          return LoaderInstallerCore.wrapOptional(await this.parseVersionJsonText(fromProfile.data));
        }
      }
    }
    if (profile.versionInfo !== undefined && profile.versionInfo !== null &&
      !Array.isArray(profile.versionInfo)) {
      return ResultFactory.success<RawLoaderVersionJson | undefined>(profile.versionInfo);
    }
    HmclLogger.getInstance().warn(
      'LoaderInstaller',
      `${this.displayName} 安装器缺少 version.json/versionInfo (${requestedLoader})`);
    return ResultFactory.failure<RawLoaderVersionJson | undefined>(
      this.code('VERSION_JSON_MISSING'),
      `${this.displayName} 安装器缺少 version.json 或 install_profile.versionInfo`);
  }

  private parseVersionJsonText(text: string): Promise<CoreResult<RawLoaderVersionJson>> {
    return new Promise<CoreResult<RawLoaderVersionJson>>((resolve) => {
      let parsed: RawLoaderVersionJson;
      try {
        parsed = JSON.parse(text) as RawLoaderVersionJson;
      } catch (error) {
        resolve(ResultFactory.failure<RawLoaderVersionJson>(
          this.code('VERSION_JSON_PARSE_FAILED'),
          `${this.displayName} version.json 不是有效 JSON`,
          LoaderInstallerCore.describeError(error as Object)));
        return;
      }
      if (parsed === undefined || parsed === null || Array.isArray(parsed)) {
        resolve(ResultFactory.failure<RawLoaderVersionJson>(
          this.code('VERSION_JSON_PARSE_FAILED'),
          `${this.displayName} version.json 内容为空或格式无效`));
        return;
      }
      resolve(ResultFactory.success<RawLoaderVersionJson>(parsed));
    });
  }

  private static wrapOptional(
    result: CoreResult<RawLoaderVersionJson>
  ): CoreResult<RawLoaderVersionJson | undefined> {
    if (!result.ok || result.data === undefined) {
      return LoaderInstallerCore.copyFailure<RawLoaderVersionJson | undefined>(
        result,
        'VERSION_JSON_PARSE_FAILED',
        'version.json 解析失败');
    }
    return ResultFactory.success<RawLoaderVersionJson | undefined>(result.data);
  }

  private async extractEmbeddedMaven(
    installerPath: string,
    entries: string[],
    librariesDir: string,
    token: CancellationToken | undefined
  ): Promise<CoreResult<number>> {
    let extracted: number = 0;
    for (const entryName of entries) {
      if (!entryName.startsWith('maven/') || entryName.endsWith('/')) {
        continue;
      }
      if (token !== undefined && token.isCancelled()) {
        return ResultFactory.failure<number>(
          this.code('CANCELLED'), '安装已取消');
      }
      const relativePath: string = entryName.substring('maven/'.length);
      if (relativePath.length === 0) {
        continue;
      }
      const destination: string | undefined =
        PathUtils.tryResolveWithin(librariesDir, relativePath);
      if (destination === undefined || destination === librariesDir) {
        return ResultFactory.failure<number>(
          this.code('UNSAFE_MAVEN_PATH'),
          `${this.displayName} 安装器包含不安全的 maven 条目: ${entryName}`);
      }
      const bytesResult: CoreResult<Uint8Array | undefined> =
        await ZipMetadataReader.readEntryBytes(installerPath, entryName);
      if (!bytesResult.ok || bytesResult.data === undefined) {
        return LoaderInstallerCore.copyFailure<number>(
          bytesResult,
          this.code('EMBEDDED_MAVEN_READ_FAILED'),
          `读取 ${this.displayName} 内嵌 maven 条目失败: ${entryName}`);
      }
      const writeResult: CoreResult<boolean> =
        await FileSystemHelper.writeBytes(destination, bytesResult.data);
      if (!writeResult.ok) {
        return LoaderInstallerCore.copyFailure<number>(
          writeResult,
          this.code('EMBEDDED_MAVEN_WRITE_FAILED'),
          `释放 ${this.displayName} 内嵌 maven 条目失败: ${entryName}`);
      }
      extracted++;
    }
    return ResultFactory.success<number>(extracted);
  }

  // ---------------------------------------------------------------------------
  // Library plan
  // ---------------------------------------------------------------------------

  private buildLibraryTasks(
    versionLibraries: LibraryEntry[] | undefined,
    profileLibraries: LibraryEntry[] | undefined,
    librariesDir: string
  ): DownloadTaskItem[] {
    const tasks: DownloadTaskItem[] = [];
    const seenDestinations: string[] = [];
    this.appendLibraryTasks(tasks, seenDestinations, versionLibraries, librariesDir);
    this.appendLibraryTasks(tasks, seenDestinations, profileLibraries, librariesDir);
    return tasks;
  }

  private appendLibraryTasks(
    tasks: DownloadTaskItem[],
    seenDestinations: string[],
    libraries: LibraryEntry[] | undefined,
    librariesDir: string
  ): void {
    if (libraries === undefined || !Array.isArray(libraries)) {
      return;
    }
    for (const library of libraries) {
      if (library === undefined || library === null) {
        continue;
      }
      if (typeof library.name !== 'string' || library.name.length === 0) {
        continue;
      }
      if (!GameInstallTask.isLibraryAllowed(library)) {
        continue;
      }
      const relativePath: string | undefined =
        GameInstallTask.deriveLibraryRelativePath(library.name);
      if (relativePath === undefined) {
        HmclLogger.getInstance().warn(
          'LoaderInstaller', `无法解析依赖库路径: ${library.name}`);
        continue;
      }
      const destination: string | undefined =
        PathUtils.tryResolveWithin(librariesDir, relativePath);
      if (destination === undefined) {
        HmclLogger.getInstance().warn(
          'LoaderInstaller', `依赖库路径越界，已跳过: ${library.name}`);
        continue;
      }
      if (seenDestinations.indexOf(destination) >= 0) {
        continue;
      }
      let artifact: ArtifactDownloadInfo | undefined = undefined;
      if (library.downloads !== undefined && library.downloads !== null &&
        library.downloads.artifact !== undefined &&
        library.downloads.artifact !== null) {
        artifact = library.downloads.artifact;
      }
      let officialUrl: string = '';
      let expectedSha1: string | undefined = undefined;
      let expectedSize: number | undefined = undefined;
      if (artifact !== undefined && artifact !== null) {
        if (typeof artifact.url === 'string') {
          const trimmedUrl: string = artifact.url.trim();
          if (trimmedUrl.length > 0) {
            officialUrl = trimmedUrl;
          }
        }
        if (typeof artifact.sha1 === 'string' && artifact.sha1.trim().length > 0) {
          expectedSha1 = artifact.sha1.trim().toLowerCase();
        }
        if (artifact.size !== undefined && artifact.size >= 0) {
          expectedSize = artifact.size;
        }
      }
      if (officialUrl.length === 0) {
        let baseUrl: string = '';
        if (typeof library.url === 'string' && library.url.trim().length > 0) {
          baseUrl = library.url.trim();
        } else {
          baseUrl = this.getDefaultMavenBase();
        }
        if (!baseUrl.endsWith('/')) {
          baseUrl += '/';
        }
        officialUrl = baseUrl + relativePath;
      }
      let primaryUrl: string = this.provider.rewriteUrl(officialUrl);
      if (primaryUrl.trim().length === 0) {
        primaryUrl = officialUrl;
      }
      const task: DownloadTaskItem = {
        id: this.loaderName + '-library:' + relativePath,
        url: primaryUrl,
        destinationPath: destination
      };
      if (primaryUrl !== officialUrl) {
        task.fallbackUrls = [officialUrl];
      }
      if (expectedSha1 !== undefined) {
        task.expectedSha1 = expectedSha1;
      }
      if (expectedSize !== undefined) {
        task.expectedSize = expectedSize;
      }
      tasks.push(task);
      seenDestinations.push(destination);
    }
  }

  private getDefaultMavenBase(): string {
    return this.neoForge ? NEOFORGE_MAVEN_BASE_URL : FORGE_MAVEN_BASE_URL;
  }

  // ---------------------------------------------------------------------------
  // Metadata commit and cleanup
  // ---------------------------------------------------------------------------

  private async writeMetadataFiles(
    jsonPath: string,
    profilePath: string,
    versionJsonText: string,
    profileText: string
  ): Promise<CoreResult<boolean>> {
    const jsonTempPath: string = jsonPath + '.tmp';
    const profileTempPath: string = profilePath + '.tmp';
    try {
      const profileWrite: CoreResult<boolean> =
        await FileSystemHelper.writeText(profileTempPath, profileText);
      if (!profileWrite.ok) {
        await this.removeTempFiles(profileTempPath, jsonTempPath);
        return LoaderInstallerCore.copyFailure<boolean>(
          profileWrite,
          this.code('METADATA_WRITE_FAILED'),
          `写入 ${this.displayName} install_profile.json 失败: ${profilePath}`);
      }
      const jsonWrite: CoreResult<boolean> =
        await FileSystemHelper.writeText(jsonTempPath, versionJsonText);
      if (!jsonWrite.ok) {
        await this.removeTempFiles(profileTempPath, jsonTempPath);
        return LoaderInstallerCore.copyFailure<boolean>(
          jsonWrite,
          this.code('METADATA_WRITE_FAILED'),
          `写入 ${this.displayName} 版本 JSON 失败: ${jsonPath}`);
      }
      const profileMove: CoreResult<boolean> =
        await FileSystemHelper.moveFile(profileTempPath, profilePath, true);
      if (!profileMove.ok) {
        await this.removeTempFiles(profileTempPath, jsonTempPath);
        return LoaderInstallerCore.copyFailure<boolean>(
          profileMove,
          this.code('METADATA_COMMIT_FAILED'),
          `提交 ${this.displayName} install_profile.json 失败: ${profilePath}`);
      }
      const jsonMove: CoreResult<boolean> =
        await FileSystemHelper.moveFile(jsonTempPath, jsonPath, true);
      if (!jsonMove.ok) {
        await this.removeTempFiles(jsonTempPath, profileTempPath);
        return LoaderInstallerCore.copyFailure<boolean>(
          jsonMove,
          this.code('METADATA_COMMIT_FAILED'),
          `提交 ${this.displayName} 版本 JSON 失败: ${jsonPath}`);
      }
      return ResultFactory.success<boolean>(true);
    } catch (error) {
      await this.removeTempFiles(jsonTempPath, profileTempPath);
      return ResultFactory.failure<boolean>(
        this.code('METADATA_COMMIT_FAILED'),
        `写入 ${this.displayName} 版本元数据失败: ${jsonPath}`,
        LoaderInstallerCore.describeError(error as Object));
    }
  }

  private async removeTempFiles(firstPath: string, secondPath: string): Promise<void> {
    try {
      await FileSystemHelper.removeRecursive(firstPath);
    } catch (error) {
      // Best-effort cleanup.
    }
    try {
      await FileSystemHelper.removeRecursive(secondPath);
    } catch (error) {
      // Best-effort cleanup.
    }
  }

  // ---------------------------------------------------------------------------
  // HTTP and shared utilities
  // ---------------------------------------------------------------------------

  private async httpGet(url: string): Promise<LoaderHttpResult> {
    let request: http.HttpRequest | undefined = undefined;
    try {
      request = http.createHttp();
      const headers: Record<string, string> = {
        'Accept': 'application/json, application/xml, text/xml, */*',
        'User-Agent': LOADER_USER_AGENT
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: DEFAULT_TIMEOUT_MS,
        readTimeout: DEFAULT_TIMEOUT_MS,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      };
      const response: http.HttpResponse = await request.request(url, options);
      let body: string = '';
      if (typeof response.result === 'string') {
        body = response.result;
      }
      return {
        completed: true,
        status: response.responseCode,
        body: body,
        errorMessage: ''
      };
    } catch (error) {
      return {
        completed: false,
        status: 0,
        body: '',
        errorMessage: LoaderInstallerCore.describeError(error as Object)
      };
    } finally {
      if (request !== undefined) {
        try {
          request.destroy();
        } catch (error) {
          // Request already destroyed.
        }
      }
    }
  }

  private createDownloadOptions(): DownloadOptions {
    const options: DownloadOptions = {
      maxConcurrency: LOADER_INSTALL_OPTIONS.maxConcurrency,
      maxRetries: LOADER_INSTALL_OPTIONS.maxRetries,
      timeoutMs: DEFAULT_TIMEOUT_MS,
      verifySha1: LOADER_INSTALL_OPTIONS.verifySha1
    };
    return options;
  }

  private code(suffix: string): string {
    return (this.neoForge ? 'NEOFORGE_' : 'FORGE_') + suffix;
  }

  private static collectUrls(source: string[] | undefined): string[] {
    const urls: string[] = [];
    if (source === undefined) {
      return urls;
    }
    for (const rawUrl of source) {
      if (typeof rawUrl !== 'string') {
        continue;
      }
      const trimmed: string = rawUrl.trim();
      if (trimmed.length === 0 || urls.indexOf(trimmed) >= 0) {
        continue;
      }
      urls.push(trimmed);
    }
    return urls;
  }

  private static appendUnique(values: string[], value: string): void {
    if (value.length > 0 && values.indexOf(value) < 0) {
      values.push(value);
    }
  }

  private static stripBom(value: string): string {
    if (value.length > 0 && value.charCodeAt(0) === 0xfeff) {
      return value.substring(1);
    }
    return value;
  }

  private static copyFailure<T>(
    source: FailureCarrier,
    fallbackCode: string,
    fallbackMessage: string
  ): CoreResult<T> {
    if (source.error !== undefined) {
      return ResultFactory.failure<T>(source.error.code, source.error.message, source.error.detail);
    }
    return ResultFactory.failure<T>(fallbackCode, fallbackMessage);
  }

  private static describeError(error: Object): string {
    if (error === undefined || error === null) {
      return '未知错误';
    }
    const be: BusinessError = error as BusinessError;
    if (typeof be.code === 'number' && typeof be.message === 'string' && be.message.length > 0) {
      return `[${be.code}] ${be.message}`;
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}

/**
 * Forge installer with structured parsing of BMCLAPI's /forge/minecraft
 * endpoint or the official maven-metadata.xml fallback.
 */
export class ForgeInstaller {
  private readonly core: LoaderInstallerCore;

  public constructor(
    minecraftDir: string,
    provider: IDownloadProvider,
    scheduler?: IDownloadScheduler
  ) {
    this.core = new LoaderInstallerCore(minecraftDir, provider, scheduler, false);
  }

  public async listForgeVersions(mcVersion: string): Promise<CoreResult<string[]>> {
    return await this.core.listVersions(mcVersion);
  }

  public getDefaultVersionId(mcVersion: string, loaderVersion: string): string {
    return this.core.getDefaultVersionId(mcVersion, loaderVersion);
  }

  public async installForge(
    mcVersion: string,
    loaderVersion: string,
    customVersionId?: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<ForgeInstallReport>> {
    return await this.core.install(
      mcVersion, loaderVersion, customVersionId, token, onProgress);
  }
}
