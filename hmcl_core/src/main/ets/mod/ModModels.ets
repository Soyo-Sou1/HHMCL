import { CancellationToken, CoreResult, ProgressListener } from '../common/CoreTypes';

export enum ModLoaderType {
  VANILLA = 'vanilla',
  FABRIC = 'fabric',
  NEOFORGE = 'neoforge',
  FORGE = 'forge',
  QUILT = 'quilt',
  UNKNOWN = 'unknown'
}

export interface LocalModInfo {
  fileName: string;
  filePath: string;
  fileSizeBytes: number;
  enabled: boolean;           // true: .jar, false: .jar.disabled
  modId: string;
  displayName: string;
  version: string;
  description: string;
  authors: string[];
  loader: ModLoaderType;
  iconBase64?: string;
}

export interface ModSearchQuery {
  keyword: string;
  gameVersion?: string;
  loader?: ModLoaderType;
  offset: number;
  limit: number;
  sortBy: 'relevance' | 'downloads' | 'updated' | 'newest';
}

export interface RemoteModSummary {
  projectId: string;
  slug: string;
  title: string;
  description: string;
  author: string;
  downloads: number;
  iconUrl?: string;
  categories: string[];
  supportedLoaders: string[];
  gameVersions: string[];
}

export interface RemoteModFile {
  fileName: string;
  url: string;
  sha1?: string;
  sizeBytes: number;
  primary: boolean;
}

export interface RemoteModVersion {
  versionId: string;
  projectId: string;
  name: string;
  versionNumber: string;
  gameVersions: string[];
  loaders: string[];
  files: RemoteModFile[];
  datePublished: string;
}

export interface ModpackManifest {
  format: 'mrpack' | 'curseforge' | 'mcbbs';
  name: string;
  versionId: string;
  summary: string;
  minecraftVersion: string;
  loader: ModLoaderType;
  loaderVersion?: string;
  fileCount: number;
}

export interface ILocalModManager {
  scanMods(modsDir: string): Promise<CoreResult<LocalModInfo[]>>;
  setModEnabled(mod: LocalModInfo, enabled: boolean): Promise<CoreResult<LocalModInfo>>;
  deleteMod(mod: LocalModInfo): Promise<CoreResult<boolean>>;
  importModFile(sourcePath: string, modsDir: string): Promise<CoreResult<LocalModInfo>>;
}

export interface IRemoteModRepository {
  searchMods(query: ModSearchQuery): Promise<CoreResult<RemoteModSummary[]>>;
  listModVersions(
    projectId: string,
    gameVersion?: string,
    loader?: ModLoaderType
  ): Promise<CoreResult<RemoteModVersion[]>>;
  downloadModVersion(
    version: RemoteModVersion,
    modsDir: string,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<LocalModInfo>>;
}
