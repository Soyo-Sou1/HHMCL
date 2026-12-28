import { CancellationToken, CoreResult, ProgressListener } from '../common/CoreTypes';

export enum DownloadSourceType {
  BMCLAPI = 'bmclapi',
  OFFICIAL = 'official'
}

export enum MinecraftReleaseType {
  RELEASE = 'release',
  SNAPSHOT = 'snapshot',
  OLD_BETA = 'old_beta',
  OLD_ALPHA = 'old_alpha'
}

export interface VersionSummary {
  id: string;
  type: MinecraftReleaseType;
  url: string;
  time: string;
  releaseTime: string;
  sha1?: string;
}

export interface VersionManifest {
  latestRelease: string;
  latestSnapshot: string;
  versions: VersionSummary[];
}

export interface DownloadTaskItem {
  id: string;
  url: string;
  fallbackUrls?: string[];
  destinationPath: string;
  expectedSha1?: string;
  expectedSize?: number;
}

export interface DownloadOptions {
  maxConcurrency: number;
  maxRetries: number;
  timeoutMs: number;
  verifySha1: boolean;
}

export interface DownloadBatchReport {
  totalFiles: number;
  succeededFiles: number;
  skippedFiles: number;
  failedItems: DownloadTaskItem[];
}

export interface IDownloadProvider {
  getSourceType(): DownloadSourceType;
  getVersionManifestUrl(): string;
  rewriteUrl(originalUrl: string): string;
  getAssetObjectUrl(sha1: string): string;
  getFabricMetaBaseUrl(): string;
  getForgeVersionListUrls(mcVersion: string): string[];
  getForgeInstallerUrls(mcVersion: string, loaderVersion: string): string[];
  getNeoForgeVersionListUrls(mcVersion: string): string[];
  getNeoForgeInstallerUrls(mcVersion: string, loaderVersion: string): string[];
}

export interface IDownloadScheduler {
  downloadFile(
    item: DownloadTaskItem,
    options: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<string>>;

  downloadBatch(
    batchId: string,
    batchTitle: string,
    items: DownloadTaskItem[],
    options: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<DownloadBatchReport>>;
}
