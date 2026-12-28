import {
  CancellationToken,
  CoreResult,
  ProgressListener,
  ResultFactory
} from '../common/CoreTypes';
import {
  DownloadTaskItem,
  IDownloadProvider,
  IDownloadScheduler
} from '../download/DownloadModels';
import { ForgeInstallReport, LoaderInstallerCore } from './ForgeInstaller';

export interface NeoForgeInstallReport {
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

/**
 * NeoForge installer. Version lists and installers use BMCLAPI first with the
 * official NeoForged Maven as fallback; see IDownloadProvider.
 */
export class NeoForgeInstaller {
  private readonly core: LoaderInstallerCore;

  public constructor(
    minecraftDir: string,
    provider: IDownloadProvider,
    scheduler?: IDownloadScheduler
  ) {
    this.core = new LoaderInstallerCore(minecraftDir, provider, scheduler, true);
  }

  public async listNeoForgeVersions(mcVersion: string): Promise<CoreResult<string[]>> {
    return await this.core.listVersions(mcVersion);
  }

  public getDefaultVersionId(mcVersion: string, loaderVersion: string): string {
    return this.core.getDefaultVersionId(mcVersion, loaderVersion);
  }

  public async installNeoForge(
    mcVersion: string,
    loaderVersion: string,
    customVersionId?: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<NeoForgeInstallReport>> {
    const result: CoreResult<ForgeInstallReport> = await this.core.install(
      mcVersion, loaderVersion, customVersionId, token, onProgress);
    return NeoForgeInstaller.convertResult(result);
  }

  private static convertResult(
    source: CoreResult<ForgeInstallReport>
  ): CoreResult<NeoForgeInstallReport> {
    if (!source.ok || source.data === undefined) {
      if (source.error !== undefined) {
        return ResultFactory.failure<NeoForgeInstallReport>(
          source.error.code, source.error.message, source.error.detail);
      }
      return ResultFactory.failure<NeoForgeInstallReport>(
        'NEOFORGE_INSTALL_FAILED', 'NeoForge 安装失败');
    }
    const data: ForgeInstallReport = source.data;
    const report: NeoForgeInstallReport = {
      versionId: data.versionId,
      minecraftVersion: data.minecraftVersion,
      loaderVersion: data.loaderVersion,
      versionDir: data.versionDir,
      jsonPath: data.jsonPath,
      totalLibraries: data.totalLibraries,
      succeededFiles: data.succeededFiles,
      skippedFiles: data.skippedFiles,
      failedItems: data.failedItems
    };
    return ResultFactory.success<NeoForgeInstallReport>(report);
  }
}
