import { http } from '@kit.NetworkKit';
import { BusinessError, zlib } from '@kit.BasicServicesKit';
import {
  CancellationToken,
  CoreResult,
  ProgressListener,
  ProgressSnapshot,
  ResultFactory
} from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import {
  DownloadOptions,
  DownloadTaskItem,
  IDownloadScheduler
} from '../download/DownloadModels';
import {
  IRuntimeManager,
  JavaRuntimeDownloadOption,
  JavaRuntimeInfo
} from './RuntimeModels';

const LOG_TAG: string = 'JavaRuntimeInstaller';
const CATALOG_USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; OpenJDK Installer)';
const CATALOG_TIMEOUT_MS: number = 10000;
const CATALOG_URLS: string[] = [
  'https://raw.githubusercontent.com/LZZLHY/mc-ohos-resources/main/catalog/source.json',
  'https://cdn.jsdelivr.net/gh/LZZLHY/mc-ohos-resources@main/catalog/source.json'
];

interface RawCatalogRecommendationTrack {
  recommendedBuildIds?: string[];
}

interface RawCatalogRecommendations {
  stable?: RawCatalogRecommendationTrack;
  preview?: RawCatalogRecommendationTrack;
}

interface RawCatalogRuntime {
  id?: string;
  javaMajor?: number;
  displayName?: string;
  recommendations?: RawCatalogRecommendations;
}

interface RawCatalogArchive {
  type?: string;
  fileName?: string;
  sizeBytes?: number;
  sha256?: string;
}

interface RawCatalogDownload {
  sourceId?: string;
  transport?: string;
  url?: string;
}

interface RawCatalogBuild {
  id?: string;
  runtimeId?: string;
  javaVersion?: string;
  archive?: RawCatalogArchive;
  downloads?: RawCatalogDownload[];
  status?: string;
}

interface RawRuntimeCatalog {
  schemaVersion?: number;
  runtimes?: RawCatalogRuntime[];
  builds?: RawCatalogBuild[];
}

/**
 * Automatic OpenJDK (Java 8 / 17 / 21 / 25) downloader, native zip extractor,
 * and JAVA_HOME registrar for HarmonyOS 7 (arm64 / musl).
 *
 * Uses LZZLHY/mc-ohos-resources catalog (with domestic web mirror + GitHub
 * fallback and built-in verified fallback definitions when catalog fetch fails).
 */
export class JavaRuntimeInstaller {
  private readonly runtimesRootDir: string;
  private readonly downloadScheduler: IDownloadScheduler;
  private readonly runtimeManager: IRuntimeManager;

  public constructor(
    filesDir: string,
    downloadScheduler: IDownloadScheduler,
    runtimeManager: IRuntimeManager
  ) {
    this.runtimesRootDir = PathUtils.join(PathUtils.normalize(filesDir), 'runtimes');
    this.downloadScheduler = downloadScheduler;
    this.runtimeManager = runtimeManager;
  }

  public getRuntimesRootDir(): string {
    return this.runtimesRootDir;
  }

  /**
   * Fetch available OHOS ARM64 OpenJDK builds. Falls back gracefully to the
   * verified built-in catalog when GitHub / CDN cannot be reached.
   */
  public async fetchAvailableRuntimes(preferMirror: boolean): Promise<JavaRuntimeDownloadOption[]> {
    for (const url of CATALOG_URLS) {
      const parsed: JavaRuntimeDownloadOption[] | undefined = await this.tryFetchCatalog(url, preferMirror);
      if (parsed !== undefined && parsed.length > 0) {
        return parsed;
      }
    }
    HmclLogger.getInstance().warn(LOG_TAG, '在线 OpenJDK 目录暂不可达，已使用内置验证源列表');
    return JavaRuntimeInstaller.buildFallbackOptions(preferMirror);
  }

  /**
   * Find the recommended download option matching a Minecraft version's required Java major.
   */
  public async findRecommendedOptionForMajor(
    requiredMajor: number,
    preferMirror: boolean
  ): Promise<JavaRuntimeDownloadOption | undefined> {
    const options: JavaRuntimeDownloadOption[] = await this.fetchAvailableRuntimes(preferMirror);
    for (const item of options) {
      if (item.majorVersion === requiredMajor) {
        return item;
      }
    }
    let bestHigher: JavaRuntimeDownloadOption | undefined = undefined;
    for (const item of options) {
      if (item.majorVersion > requiredMajor) {
        if (bestHigher === undefined || item.majorVersion < bestHigher.majorVersion) {
          bestHigher = item;
        }
      }
    }
    return bestHigher !== undefined ? bestHigher : (options.length > 0 ? options[0] : undefined);
  }

  /**
   * Download, unzip via HarmonyOS native zlib, locate JAVA_HOME, register in
   * RuntimeManager, and clean up the temporary zip archive.
   */
  public async installRuntime(
    option: JavaRuntimeDownloadOption,
    downloadOptions: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<JavaRuntimeInfo>> {
    const taskId: string = `jdk-${option.majorVersion}-${option.id}`;
    const taskTitle: string = `自动配置 ${option.displayName} (${option.javaVersion})`;
    const cacheDir: string = PathUtils.join(this.runtimesRootDir, '.cache');
    const archivePath: string = PathUtils.join(cacheDir, option.fileName);
    const extractDir: string = PathUtils.join(this.runtimesRootDir, option.id);

    const ensureCache = await FileSystemHelper.ensureDir(cacheDir);
    if (!ensureCache.ok) {
      return ResultFactory.failure<JavaRuntimeInfo>(
        'JDK_INSTALL_DIR_FAILED',
        `创建 OpenJDK 缓存目录失败: ${ensureCache.error !== undefined ? ensureCache.error.message : ''}`
      );
    }

    const item: DownloadTaskItem = {
      id: taskId,
      url: option.primaryUrl,
      fallbackUrls: option.fallbackUrls.slice(),
      destinationPath: archivePath,
      expectedSize: option.sizeBytes
    };

    const dlOptions: DownloadOptions = {
      maxConcurrency: 1,
      maxRetries: Math.max(2, downloadOptions.maxRetries),
      timeoutMs: Math.max(60000, downloadOptions.timeoutMs),
      verifySha1: false
    };

    HmclLogger.getInstance().info(LOG_TAG, `开始下载 ${option.displayName}: ${option.primaryUrl}`);
    const downloadResult: CoreResult<string> = await this.downloadScheduler.downloadFile(
      item,
      dlOptions,
      token,
      (snapshot: ProgressSnapshot) => {
        if (onProgress !== undefined) {
          const scaledPercent: number = Math.min(88, Math.floor(snapshot.percent * 0.88));
          const mapped: ProgressSnapshot = {
            taskId: taskId,
            title: taskTitle,
            stage: snapshot.stage === 'completed' ? 'verifying' : snapshot.stage,
            completedBytes: snapshot.completedBytes,
            totalBytes: snapshot.totalBytes > 0 ? snapshot.totalBytes : option.sizeBytes,
            completedItems: 0,
            totalItems: 2,
            speedBytesPerSec: snapshot.speedBytesPerSec,
            percent: scaledPercent,
            finished: false,
            failed: false
          };
          onProgress(mapped);
        }
      }
    );

    if (!downloadResult.ok) {
      const errMsg: string = downloadResult.error !== undefined ? downloadResult.error.message : '下载失败';
      this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 0, true, errMsg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_DOWNLOAD_FAILED', errMsg);
    }

    if (token !== undefined && token.isCancelled()) {
      this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 0, true, '已取消 OpenJDK 安装');
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_INSTALL_CANCELLED', '已取消 OpenJDK 安装');
    }

    this.emitStage(onProgress, taskId, taskTitle, 'verifying', option.sizeBytes, 90, 1);

    await FileSystemHelper.removeRecursive(extractDir);
    const ensureExtract = await FileSystemHelper.ensureDir(extractDir);
    if (!ensureExtract.ok) {
      const errMsg: string = '创建 OpenJDK 解压目录失败';
      this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 90, true, errMsg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_EXTRACT_DIR_FAILED', errMsg);
    }

    try {
      const unzipOptions: zlib.Options = {
        level: zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION,
        memLevel: zlib.MemLevel.MEM_LEVEL_DEFAULT,
        strategy: zlib.CompressStrategy.COMPRESS_STRATEGY_DEFAULT_STRATEGY
      };
      await zlib.decompressFile(archivePath, extractDir, unzipOptions);
    } catch (error) {
      const errMsg: string = `解压 OpenJDK 安装包失败: ${JavaRuntimeInstaller.describeError(error)}`;
      HmclLogger.getInstance().error(LOG_TAG, errMsg);
      this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 92, true, errMsg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_UNZIP_FAILED', errMsg);
    }

    // Remove downloaded zip archive to save mobile storage.
    await FileSystemHelper.removeRecursive(archivePath);

    this.emitStage(onProgress, taskId, taskTitle, 'verifying', option.sizeBytes, 96, 1);

    const resolvedHome: string | undefined = await this.locateJavaHome(extractDir);
    if (resolvedHome === undefined) {
      const errMsg: string = `解压完成但未在 ${extractDir} 中找到有效的 OpenJDK 目录结构`;
      this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 96, true, errMsg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_HOME_NOT_FOUND', errMsg);
    }

    const label: string = `${option.displayName} (${option.javaVersion})`;
    const regResult: CoreResult<JavaRuntimeInfo> =
      await this.runtimeManager.registerJavaRuntimeDir(resolvedHome, label);
    if (!regResult.ok || regResult.data === undefined) {
      const errMsg: string = regResult.error !== undefined ? regResult.error.message : '注册 OpenJDK 失败';
      this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 98, true, errMsg);
      return ResultFactory.failure<JavaRuntimeInfo>('JDK_REGISTER_FAILED', errMsg);
    }

    HmclLogger.getInstance().info(LOG_TAG, `OpenJDK 自动配置成功: ${regResult.data.name} -> ${regResult.data.homeDir}`);
    this.emitFinal(onProgress, taskId, taskTitle, option.sizeBytes, 100, false, undefined);
    return regResult;
  }

  private async locateJavaHome(rootDir: string): Promise<string | undefined> {
    if (this.looksLikeJavaHome(rootDir)) {
      return rootDir;
    }
    const listRes: CoreResult<string[]> = await FileSystemHelper.listDir(rootDir);
    if (!listRes.ok || listRes.data === undefined) {
      return undefined;
    }
    for (const entry of listRes.data) {
      const candidate: string = PathUtils.join(rootDir, entry);
      if (FileSystemHelper.isDirectorySync(candidate) && this.looksLikeJavaHome(candidate)) {
        return candidate;
      }
    }
    for (const entry of listRes.data) {
      const firstLevel: string = PathUtils.join(rootDir, entry);
      if (!FileSystemHelper.isDirectorySync(firstLevel)) {
        continue;
      }
      const nestedList: CoreResult<string[]> = await FileSystemHelper.listDir(firstLevel);
      if (!nestedList.ok || nestedList.data === undefined) {
        continue;
      }
      for (const sub of nestedList.data) {
        const candidate: string = PathUtils.join(firstLevel, sub);
        if (FileSystemHelper.isDirectorySync(candidate) && this.looksLikeJavaHome(candidate)) {
          return candidate;
        }
      }
    }
    return undefined;
  }

  private looksLikeJavaHome(dir: string): boolean {
    return FileSystemHelper.isFileSync(PathUtils.join(dir, 'lib', 'server', 'libjvm.so')) ||
      FileSystemHelper.isFileSync(PathUtils.join(dir, 'jre', 'lib', 'aarch64', 'server', 'libjvm.so')) ||
      FileSystemHelper.isFileSync(PathUtils.join(dir, 'lib', 'aarch64', 'server', 'libjvm.so')) ||
      FileSystemHelper.isFileSync(PathUtils.join(dir, 'jre', 'lib', 'server', 'libjvm.so'));
  }

  private async tryFetchCatalog(
    url: string,
    preferMirror: boolean
  ): Promise<JavaRuntimeDownloadOption[] | undefined> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const headers: Record<string, string> = {};
      headers['User-Agent'] = CATALOG_USER_AGENT;
      headers['Accept'] = 'application/json';
      const reqOptions: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: CATALOG_TIMEOUT_MS,
        readTimeout: CATALOG_TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      };
      const response: http.HttpResponse = await client.request(url, reqOptions);
      if (response.responseCode < 200 || response.responseCode >= 300) {
        return undefined;
      }
      const rawText: string = typeof response.result === 'string' ? response.result : '';
      if (rawText.length === 0) {
        return undefined;
      }
      const parsed: RawRuntimeCatalog = JSON.parse(rawText) as RawRuntimeCatalog;
      return JavaRuntimeInstaller.parseCatalog(parsed, preferMirror);
    } catch (error) {
      HmclLogger.getInstance().debug(
        LOG_TAG,
        `拉取目录失败 (${url}): ${JavaRuntimeInstaller.describeError(error)}`
      );
      return undefined;
    } finally {
      try {
        client.destroy();
      } catch (closeErr) {
        // Ignore cleanup failure.
      }
    }
  }

  private static parseCatalog(
    catalog: RawRuntimeCatalog,
    preferMirror: boolean
  ): JavaRuntimeDownloadOption[] {
    if (catalog.runtimes === undefined || catalog.builds === undefined) {
      return [];
    }
    const buildById: Map<string, RawCatalogBuild> = new Map<string, RawCatalogBuild>();
    for (const build of catalog.builds) {
      if (build.id !== undefined && build.id.length > 0 && build.status !== 'disabled') {
        buildById.set(build.id, build);
      }
    }

    const result: JavaRuntimeDownloadOption[] = [];
    for (const rt of catalog.runtimes) {
      if (rt.javaMajor === undefined || rt.javaMajor <= 0) {
        continue;
      }
      const selectedBuild: RawCatalogBuild | undefined =
        JavaRuntimeInstaller.pickRecommendedBuild(rt, buildById);
      if (selectedBuild === undefined || selectedBuild.archive === undefined) {
        continue;
      }
      const urls: string[] = JavaRuntimeInstaller.extractSingleFileUrls(selectedBuild, preferMirror);
      if (urls.length === 0) {
        continue;
      }
      const option: JavaRuntimeDownloadOption = {
        id: selectedBuild.id !== undefined ? selectedBuild.id : `jdk${rt.javaMajor}-ohos`,
        majorVersion: rt.javaMajor,
        displayName: rt.displayName !== undefined && rt.displayName.length > 0
          ? rt.displayName
          : `OpenJDK ${rt.javaMajor} for OHOS`,
        javaVersion: selectedBuild.javaVersion !== undefined ? selectedBuild.javaVersion : `${rt.javaMajor}`,
        fileName: selectedBuild.archive.fileName !== undefined
          ? selectedBuild.archive.fileName
          : `jdk${rt.javaMajor}-ohos.zip`,
        sizeBytes: selectedBuild.archive.sizeBytes !== undefined ? selectedBuild.archive.sizeBytes : 0,
        sha256: selectedBuild.archive.sha256 !== undefined ? selectedBuild.archive.sha256 : '',
        primaryUrl: urls[0],
        fallbackUrls: urls.slice(1),
        recommendedFor: JavaRuntimeInstaller.recommendedMcScope(rt.javaMajor)
      };
      result.push(option);
    }

    result.sort((a: JavaRuntimeDownloadOption, b: JavaRuntimeDownloadOption) => a.majorVersion - b.majorVersion);
    return result;
  }

  private static pickRecommendedBuild(
    rt: RawCatalogRuntime,
    buildById: Map<string, RawCatalogBuild>
  ): RawCatalogBuild | undefined {
    const recIds: string[] = [];
    if (rt.recommendations !== undefined &&
      rt.recommendations.stable !== undefined &&
      rt.recommendations.stable.recommendedBuildIds !== undefined) {
      for (const id of rt.recommendations.stable.recommendedBuildIds) {
        recIds.push(id);
      }
    }
    for (const id of recIds) {
      const candidate: RawCatalogBuild | undefined = buildById.get(id);
      if (candidate !== undefined && JavaRuntimeInstaller.extractSingleFileUrls(candidate, true).length > 0) {
        return candidate;
      }
    }
    return undefined;
  }

  private static extractSingleFileUrls(build: RawCatalogBuild, preferMirror: boolean): string[] {
    if (build.downloads === undefined) {
      return [];
    }
    const webUrls: string[] = [];
    const githubUrls: string[] = [];
    const otherUrls: string[] = [];
    for (const dl of build.downloads) {
      if (dl.transport !== 'single-file' || dl.url === undefined || dl.url.length === 0) {
        continue;
      }
      if (dl.sourceId === 'web') {
        webUrls.push(dl.url);
      } else if (dl.sourceId === 'github') {
        githubUrls.push(dl.url);
      } else {
        otherUrls.push(dl.url);
      }
    }
    const ordered: string[] = [];
    if (preferMirror) {
      for (const u of webUrls) {
        ordered.push(u);
      }
      for (const u of otherUrls) {
        ordered.push(u);
      }
      for (const u of githubUrls) {
        ordered.push(u);
      }
    } else {
      for (const u of githubUrls) {
        ordered.push(u);
      }
      for (const u of webUrls) {
        ordered.push(u);
      }
      for (const u of otherUrls) {
        ordered.push(u);
      }
    }
    return ordered;
  }

  private static recommendedMcScope(majorVersion: number): string {
    if (majorVersion <= 8) {
      return '适用 Minecraft 1.16.5 及以下（1.7.10 / 1.12.2 等经典版本）';
    }
    if (majorVersion === 17) {
      return '适用 Minecraft 1.17 ~ 1.20.4（1.20.1 模组主流版本）';
    }
    if (majorVersion === 21) {
      return '适用 Minecraft 1.20.5 ~ 1.21.x 现代版本';
    }
    return '适用 Minecraft 最新快照与 26.x 前沿版本';
  }

  public static buildFallbackOptions(preferMirror: boolean): JavaRuntimeDownloadOption[] {
    const list: JavaRuntimeDownloadOption[] = [
      JavaRuntimeInstaller.makeOption(
        'jdk8-ohos-20261027-code1',
        8,
        'OpenJDK 8 for OHOS',
        '1.8.0_452',
        'jdk8-ohos-20261027-code1.zip',
        106785307,
        'a50d049bebdbc07c1a678d51cd078e68e6b6b1533035d18693e36d7b493174c5',
        'https://amcl.lovedhy.cn/runtimes/packages/jdk8-ohos-20261027-code1.zip',
        'https://github.com/LZZLHY/mc-ohos-resources/releases/download/ohos-runtimes/jdk8-ohos-20261027-code1.zip',
        preferMirror
      ),
      JavaRuntimeInstaller.makeOption(
        'jdk17-ohos-20261027-code1',
        17,
        'OpenJDK 17 for OHOS',
        '17.0.19',
        'jdk17-ohos-20261027-code1.zip',
        187472573,
        '6f8503d4d85c0bc8228b979a6a5827ad8a3960ad0a231384e76531ca0576f6cf',
        'https://amcl.lovedhy.cn/runtimes/packages/jdk17-ohos-20261027-code1.zip',
        'https://github.com/LZZLHY/mc-ohos-resources/releases/download/ohos-runtimes/jdk17-ohos-20261027-code1.zip',
        preferMirror
      ),
      JavaRuntimeInstaller.makeOption(
        'jdk21-ohos-20261027-code2',
        21,
        'OpenJDK 21 for OHOS',
        '21.0.5',
        'jdk21-ohos-20261027-code2.zip',
        200497110,
        'a9765c3c8779f696f5d37a112108e3ae760a3b123d781640dcd29126e66c66ce',
        'https://amcl.lovedhy.cn/runtimes/packages/jdk21-ohos-20261027-code2.zip',
        'https://github.com/LZZLHY/mc-ohos-resources/releases/download/ohos-runtimes/jdk21-ohos-20261027-code2.zip',
        preferMirror
      ),
      JavaRuntimeInstaller.makeOption(
        'jdk25-ohos-20261027-code1',
        25,
        'OpenJDK 25 for OHOS',
        '25.0.4',
        'jdk25-ohos-20261027-code1.zip',
        209731156,
        '4a80ab45c7ff879d8c80ff5c8179d27a487de688649acd67ccc9e76bd0d857cd',
        'https://amcl.lovedhy.cn/runtimes/packages/jdk25-ohos-20261027-code1.zip',
        'https://github.com/LZZLHY/mc-ohos-resources/releases/download/ohos-runtimes/jdk25-ohos-20261027-code1.zip',
        preferMirror
      )
    ];
    return list;
  }

  private static makeOption(
    id: string,
    majorVersion: number,
    displayName: string,
    javaVersion: string,
    fileName: string,
    sizeBytes: number,
    sha256: string,
    mirrorUrl: string,
    githubUrl: string,
    preferMirror: boolean
  ): JavaRuntimeDownloadOption {
    return {
      id: id,
      majorVersion: majorVersion,
      displayName: displayName,
      javaVersion: javaVersion,
      fileName: fileName,
      sizeBytes: sizeBytes,
      sha256: sha256,
      primaryUrl: preferMirror ? mirrorUrl : githubUrl,
      fallbackUrls: [preferMirror ? githubUrl : mirrorUrl],
      recommendedFor: JavaRuntimeInstaller.recommendedMcScope(majorVersion)
    };
  }

  private emitStage(
    onProgress: ProgressListener | undefined,
    taskId: string,
    title: string,
    stage: string,
    totalBytes: number,
    percent: number,
    completedItems: number
  ): void {
    if (onProgress === undefined) {
      return;
    }
    const snapshot: ProgressSnapshot = {
      taskId: taskId,
      title: title,
      stage: stage,
      completedBytes: totalBytes,
      totalBytes: totalBytes,
      completedItems: completedItems,
      totalItems: 2,
      speedBytesPerSec: 0,
      percent: percent,
      finished: false,
      failed: false
    };
    onProgress(snapshot);
  }

  private emitFinal(
    onProgress: ProgressListener | undefined,
    taskId: string,
    title: string,
    totalBytes: number,
    percent: number,
    failed: boolean,
    errorMessage: string | undefined
  ): void {
    if (onProgress === undefined) {
      return;
    }
    const snapshot: ProgressSnapshot = {
      taskId: taskId,
      title: title,
      stage: failed ? 'failed' : 'completed',
      completedBytes: failed ? 0 : totalBytes,
      totalBytes: totalBytes,
      completedItems: failed ? 0 : 2,
      totalItems: 2,
      speedBytesPerSec: 0,
      percent: percent,
      finished: true,
      failed: failed,
      errorMessage: errorMessage
    };
    onProgress(snapshot);
  }

  private static describeError(error: Object): string {
    const be: BusinessError = error as BusinessError;
    if (be !== undefined && typeof be.code === 'number' && typeof be.message === 'string') {
      return `[${be.code}] ${be.message}`;
    }
    return String(error);
  }
}
