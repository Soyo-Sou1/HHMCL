import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import {
  ILocalModManager,
  LocalModInfo,
  ModLoaderType
} from './ModModels';
import { ZipMetadataReader } from './ZipMetadataReader';

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Local mod directory manager.
 *
 * Scans .jar (enabled) and .jar.disabled (disabled) files, parses metadata via
 * ZipMetadataReader and gracefully falls back to a file-name based entry when
 * a JAR is corrupt or contains no recognised mod metadata.
 */
export class LocalModManager implements ILocalModManager {
  public constructor() {
  }

  public async scanMods(modsDir: string): Promise<CoreResult<LocalModInfo[]>> {
    const trimmedDir: string = modsDir.trim();
    if (trimmedDir.length === 0) {
      return ResultFactory.failure<LocalModInfo[]>('MODS_INVALID_DIR', 'Mods 目录路径为空');
    }
    if (!FileSystemHelper.existsSync(trimmedDir)) {
      return ResultFactory.success<LocalModInfo[]>([]);
    }
    if (!FileSystemHelper.isDirectorySync(trimmedDir)) {
      return ResultFactory.failure<LocalModInfo[]>(
        'MODS_NOT_A_DIRECTORY',
        `Mods 路径不是目录: ${trimmedDir}`
      );
    }
    const listResult: CoreResult<string[]> = await FileSystemHelper.listDir(trimmedDir);
    if (!listResult.ok || listResult.data === undefined) {
      return LocalModManager.copyFailure<LocalModInfo[]>(
        listResult,
        'MODS_SCAN_FAILED',
        `读取 Mods 目录失败: ${trimmedDir}`
      );
    }
    const mods: LocalModInfo[] = [];
    for (const name of listResult.data) {
      const lower: string = name.toLowerCase();
      if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled')) {
        continue;
      }
      const filePath: string = PathUtils.join(trimmedDir, name);
      if (!FileSystemHelper.isFileSync(filePath)) {
        continue;
      }
      const enabled: boolean = !lower.endsWith('.jar.disabled');
      const infoResult: CoreResult<LocalModInfo> =
        await ZipMetadataReader.readModInfo(filePath, enabled);
      if (infoResult.ok && infoResult.data !== undefined) {
        const info: LocalModInfo = infoResult.data;
        info.enabled = enabled;
        mods.push(info);
      } else {
        HmclLogger.getInstance().warn(
          'LocalModManager',
          `解析 Mod 失败，回退为文件名: ${name}`
        );
        mods.push(await LocalModManager.createFallbackInfo(filePath, name, enabled));
      }
    }
    mods.sort((a: LocalModInfo, b: LocalModInfo): number => {
      const left: string = a.fileName.toLowerCase();
      const right: string = b.fileName.toLowerCase();
      if (left < right) {
        return -1;
      }
      if (left > right) {
        return 1;
      }
      if (a.fileName < b.fileName) {
        return -1;
      }
      if (a.fileName > b.fileName) {
        return 1;
      }
      return 0;
    });
    return ResultFactory.success<LocalModInfo[]>(mods);
  }

  /**
   * Rename between <name>.jar and <name>.jar.disabled. Existing destination
   * files are never overwritten.
   */
  public async setModEnabled(mod: LocalModInfo, enabled: boolean): Promise<CoreResult<LocalModInfo>> {
    const sourcePath: string = mod.filePath;
    const currentName: string = mod.fileName.length > 0
      ? mod.fileName
      : PathUtils.basename(sourcePath);
    if (sourcePath.trim().length === 0 || currentName.length === 0) {
      return ResultFactory.failure<LocalModInfo>('MOD_INVALID_PATH', 'Mod 文件路径无效');
    }
    if (!FileSystemHelper.isFileSync(sourcePath)) {
      return ResultFactory.failure<LocalModInfo>('MOD_NOT_FOUND', `Mod 文件不存在: ${sourcePath}`);
    }
    const lowerName: string = currentName.toLowerCase();
    let targetName: string = currentName;
    if (enabled) {
      if (lowerName.endsWith('.jar.disabled')) {
        targetName = currentName.substring(0, currentName.length - 9);
      }
    } else {
      if (!lowerName.endsWith('.jar.disabled')) {
        if (lowerName.endsWith('.jar')) {
          targetName = currentName + '.disabled';
        } else {
          return ResultFactory.failure<LocalModInfo>(
            'MOD_INVALID_NAME',
            `无法识别的 Mod 文件名: ${currentName}`
          );
        }
      }
    }
    const dir: string = PathUtils.dirname(sourcePath);
    const targetPath: string = PathUtils.join(dir, targetName);
    if (PathUtils.normalize(targetPath) !== PathUtils.normalize(sourcePath)) {
      if (FileSystemHelper.existsSync(targetPath)) {
        return ResultFactory.failure<LocalModInfo>(
          'MOD_DESTINATION_EXISTS',
          `目标 Mod 文件已存在: ${targetPath}`
        );
      }
      const moveResult: CoreResult<boolean> =
        await FileSystemHelper.moveFile(sourcePath, targetPath, false);
      if (!moveResult.ok) {
        return LocalModManager.copyFailure<LocalModInfo>(
          moveResult,
          'MOD_RENAME_FAILED',
          `重命名 Mod 文件失败: ${currentName} -> ${targetName}`
        );
      }
    }
    const infoResult: CoreResult<LocalModInfo> =
      await ZipMetadataReader.readModInfo(targetPath, enabled);
    if (infoResult.ok && infoResult.data !== undefined) {
      return infoResult;
    }
    // Rename succeeded even if metadata refresh failed: preserve known info.
    const fallback: LocalModInfo = LocalModManager.cloneMod(mod);
    fallback.fileName = targetName;
    fallback.filePath = targetPath;
    fallback.enabled = enabled;
    return ResultFactory.success<LocalModInfo>(fallback);
  }

  public async deleteMod(mod: LocalModInfo): Promise<CoreResult<boolean>> {
    const filePath: string = mod.filePath;
    if (filePath.trim().length === 0) {
      return ResultFactory.failure<boolean>('MOD_INVALID_PATH', 'Mod 文件路径为空');
    }
    if (!FileSystemHelper.existsSync(filePath)) {
      return ResultFactory.success<boolean>(false);
    }
    if (!FileSystemHelper.isFileSync(filePath)) {
      return ResultFactory.failure<boolean>(
        'MOD_NOT_A_FILE',
        `拒绝删除非普通文件: ${filePath}`
      );
    }
    const lowerName: string = PathUtils.basename(filePath).toLowerCase();
    if (!lowerName.endsWith('.jar') && !lowerName.endsWith('.jar.disabled')) {
      return ResultFactory.failure<boolean>(
        'MOD_INVALID_NAME',
        `拒绝删除非 .jar/.jar.disabled 文件: ${filePath}`
      );
    }
    const removeResult: CoreResult<boolean> =
      await FileSystemHelper.removeRecursive(filePath);
    if (!removeResult.ok) {
      return LocalModManager.copyFailure<boolean>(
        removeResult,
        'MOD_DELETE_FAILED',
        `删除 Mod 文件失败: ${filePath}`
      );
    }
    return ResultFactory.success<boolean>(removeResult.data === true);
  }

  public async importModFile(sourcePath: string, modsDir: string): Promise<CoreResult<LocalModInfo>> {
    const trimmedSource: string = sourcePath.trim();
    const trimmedDir: string = modsDir.trim();
    if (trimmedSource.length === 0 || trimmedDir.length === 0) {
      return ResultFactory.failure<LocalModInfo>(
        'MOD_INVALID_PATH',
        '源 Mod 文件路径或目标 Mods 目录为空'
      );
    }
    if (!FileSystemHelper.isFileSync(trimmedSource)) {
      return ResultFactory.failure<LocalModInfo>(
        'MOD_SOURCE_NOT_FOUND',
        `待导入的 Mod 文件不存在: ${trimmedSource}`
      );
    }
    const fileName: string = PathUtils.basename(trimmedSource);
    const lowerName: string = fileName.toLowerCase();
    if (!lowerName.endsWith('.jar') && !lowerName.endsWith('.jar.disabled')) {
      return ResultFactory.failure<LocalModInfo>(
        'MOD_INVALID_FILE',
        `只能导入 .jar 或 .jar.disabled 文件: ${fileName}`
      );
    }
    const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(trimmedDir);
    if (!dirResult.ok) {
      return LocalModManager.copyFailure<LocalModInfo>(
        dirResult,
        'MODS_DIR_FAILED',
        `无法创建 Mods 目录: ${trimmedDir}`
      );
    }
    const normalizedDir: string = PathUtils.normalize(trimmedDir);
    const targetPath: string | undefined =
      PathUtils.tryResolveWithin(normalizedDir, fileName);
    if (targetPath === undefined) {
      return ResultFactory.failure<LocalModInfo>(
        'MOD_INVALID_DESTINATION',
        `无法解析导入目标路径: ${fileName}`
      );
    }
    const enabled: boolean = !lowerName.endsWith('.jar.disabled');
    if (PathUtils.normalize(trimmedSource) !== PathUtils.normalize(targetPath)) {
      if (FileSystemHelper.existsSync(targetPath)) {
        return ResultFactory.failure<LocalModInfo>(
          'MOD_DESTINATION_EXISTS',
          `目标 Mods 目录中已存在同名文件: ${fileName}`
        );
      }
      const copyResult: CoreResult<boolean> =
        await FileSystemHelper.copyFile(trimmedSource, targetPath, false);
      if (!copyResult.ok) {
        return LocalModManager.copyFailure<LocalModInfo>(
          copyResult,
          'MOD_IMPORT_FAILED',
          `导入 Mod 文件失败: ${fileName}`
        );
      }
    }
    const infoResult: CoreResult<LocalModInfo> =
      await ZipMetadataReader.readModInfo(targetPath, enabled);
    if (infoResult.ok && infoResult.data !== undefined) {
      return infoResult;
    }
    HmclLogger.getInstance().warn(
      'LocalModManager',
      `导入的 Mod 无法解析元数据，回退为文件名: ${fileName}`
    );
    return ResultFactory.success<LocalModInfo>(
      await LocalModManager.createFallbackInfo(targetPath, fileName, enabled)
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  private static async createFallbackInfo(
    filePath: string,
    fileName: string,
    enabled: boolean
  ): Promise<LocalModInfo> {
    let baseName: string = fileName;
    const lower: string = baseName.toLowerCase();
    if (lower.endsWith('.jar.disabled')) {
      baseName = baseName.substring(0, baseName.length - 13);
    } else if (lower.endsWith('.jar')) {
      baseName = baseName.substring(0, baseName.length - 4);
    }
    if (baseName.length === 0) {
      baseName = fileName;
    }
    const sizeResult: CoreResult<number> = await FileSystemHelper.getFileSize(filePath);
    const size: number = (sizeResult.ok && sizeResult.data !== undefined) ? sizeResult.data : 0;
    const info: LocalModInfo = {
      fileName: fileName,
      filePath: filePath,
      fileSizeBytes: size,
      enabled: enabled,
      modId: baseName,
      displayName: baseName,
      version: '',
      description: '',
      authors: [],
      loader: ModLoaderType.UNKNOWN
    };
    return info;
  }

  private static cloneMod(mod: LocalModInfo): LocalModInfo {
    const authors: string[] = [];
    for (const author of mod.authors) {
      authors.push(author);
    }
    const copy: LocalModInfo = {
      fileName: mod.fileName,
      filePath: mod.filePath,
      fileSizeBytes: mod.fileSizeBytes,
      enabled: mod.enabled,
      modId: mod.modId,
      displayName: mod.displayName,
      version: mod.version,
      description: mod.description,
      authors: authors,
      loader: mod.loader
    };
    if (mod.iconBase64 !== undefined) {
      copy.iconBase64 = mod.iconBase64;
    }
    return copy;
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
}
