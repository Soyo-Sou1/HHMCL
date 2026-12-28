import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CoreResult, ResultFactory } from './CoreTypes';
import { PathUtils } from './PathUtils';

const READ_CHUNK_BYTES: number = 64 * 1024;

interface YieldState {
  lastYield: number;
}

/**
 * Thin, typed wrapper around @kit.CoreFileKit fileIo used by all hmcl_core
 * services. Public asynchronous operations never throw: every outcome is a
 * CoreResult. Synchronous helpers are provided for fast existence checks.
 */
export class FileSystemHelper {
  private constructor() {
  }

  // ---------------------------------------------------------------------------
  // Synchronous helpers (non-throwing unless explicitly documented)
  // ---------------------------------------------------------------------------

  public static existsSync(path: string): boolean {
    if (path.length === 0) {
      return false;
    }
    try {
      return fs.accessSync(path);
    } catch (error) {
      return false;
    }
  }

  public static isDirectorySync(path: string): boolean {
    if (!FileSystemHelper.existsSync(path)) {
      return false;
    }
    try {
      return fs.statSync(path).isDirectory();
    } catch (error) {
      return false;
    }
  }

  public static isFileSync(path: string): boolean {
    if (!FileSystemHelper.existsSync(path)) {
      return false;
    }
    try {
      return fs.statSync(path).isFile();
    } catch (error) {
      return false;
    }
  }

  /**
   * Create a directory and all missing parents. Returns true when a new
   * directory was created and false when it already existed. Throws Error on
   * I/O failures; async ensureDir() converts failures into CoreResult.
   */
  public static ensureDirSync(dirPath: string): boolean {
    if (dirPath.length === 0) {
      throw new Error('Directory path is empty');
    }
    if (FileSystemHelper.existsSync(dirPath)) {
      if (!FileSystemHelper.isDirectorySync(dirPath)) {
        throw new Error(`Path exists but is not a directory: ${dirPath}`);
      }
      return false;
    }
    fs.mkdirSync(dirPath, true);
    return true;
  }

  // ---------------------------------------------------------------------------
  // Asynchronous CoreResult API
  // ---------------------------------------------------------------------------

  /**
   * Ensure a directory exists (recursively). data=true when newly created,
   * data=false when it already existed.
   */
  public static async ensureDir(dirPath: string): Promise<CoreResult<boolean>> {
    try {
      const created: boolean = FileSystemHelper.ensureDirSync(dirPath);
      return ResultFactory.success<boolean>(created);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'FS_MKDIR_FAILED',
        `创建目录失败: ${dirPath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  public static async exists(path: string): Promise<CoreResult<boolean>> {
    return ResultFactory.success<boolean>(FileSystemHelper.existsSync(path));
  }

  /**
   * Read a UTF-8 text file.
   */
  public static async readText(filePath: string): Promise<CoreResult<string>> {
    if (filePath.length === 0) {
      return ResultFactory.failure<string>('FS_INVALID_PATH', '文件路径为空');
    }
    try {
      if (!FileSystemHelper.isFileSync(filePath)) {
        return ResultFactory.failure<string>('FS_NOT_FOUND', `文件不存在或不是普通文件: ${filePath}`);
      }
      const text: string = fs.readTextSync(filePath);
      return ResultFactory.success<string>(text);
    } catch (error) {
      return ResultFactory.failure<string>(
        'FS_READ_FAILED',
        `读取文本文件失败: ${filePath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Write a UTF-8 text file, creating parent directories when needed.
   */
  public static async writeText(filePath: string, content: string): Promise<CoreResult<boolean>> {
    if (filePath.length === 0) {
      return ResultFactory.failure<boolean>('FS_INVALID_PATH', '文件路径为空');
    }
    try {
      FileSystemHelper.ensureParentDirectorySync(filePath);
      const file: fs.File = fs.openSync(
        filePath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
      );
      try {
        fs.writeSync(file.fd, content);
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      return ResultFactory.success<boolean>(true);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'FS_WRITE_FAILED',
        `写入文本文件失败: ${filePath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Read a file into a Uint8Array.
   */
  public static async readBytes(filePath: string): Promise<CoreResult<Uint8Array>> {
    if (filePath.length === 0) {
      return ResultFactory.failure<Uint8Array>('FS_INVALID_PATH', '文件路径为空');
    }
    try {
      if (!FileSystemHelper.isFileSync(filePath)) {
        return ResultFactory.failure<Uint8Array>('FS_NOT_FOUND', `文件不存在或不是普通文件: ${filePath}`);
      }
      const file: fs.File = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      try {
        const chunks: Uint8Array[] = [];
        const chunkBuffer: ArrayBuffer = new ArrayBuffer(READ_CHUNK_BYTES);
        let total: number = 0;
        while (true) {
          const bytesRead: number = fs.readSync(file.fd, chunkBuffer);
          if (bytesRead <= 0) {
            break;
          }
          const piece: Uint8Array = new Uint8Array(bytesRead);
          piece.set(new Uint8Array(chunkBuffer, 0, bytesRead));
          chunks.push(piece);
          total += bytesRead;
        }
        const result: Uint8Array = new Uint8Array(total);
        let offset: number = 0;
        for (const piece of chunks) {
          result.set(piece, offset);
          offset += piece.byteLength;
        }
        return ResultFactory.success<Uint8Array>(result);
      } finally {
        fs.closeSync(file);
      }
    } catch (error) {
      return ResultFactory.failure<Uint8Array>(
        'FS_READ_FAILED',
        `读取二进制文件失败: ${filePath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Write raw bytes to a file, creating/truncating it and its parent directories.
   */
  public static async writeBytes(filePath: string, data: Uint8Array): Promise<CoreResult<boolean>> {
    if (filePath.length === 0) {
      return ResultFactory.failure<boolean>('FS_INVALID_PATH', '文件路径为空');
    }
    try {
      FileSystemHelper.ensureParentDirectorySync(filePath);
      const buffer: ArrayBuffer = new ArrayBuffer(data.byteLength);
      const view: Uint8Array = new Uint8Array(buffer);
      view.set(data);

      const file: fs.File = fs.openSync(
        filePath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
      );
      try {
        let writtenTotal: number = 0;
        while (writtenTotal < data.byteLength) {
          const remaining: ArrayBuffer = writtenTotal === 0
            ? buffer
            : buffer.slice(writtenTotal);
          const written: number = fs.writeSync(file.fd, remaining);
          if (written <= 0) {
            throw new Error('写入返回 0 字节');
          }
          writtenTotal += written;
        }
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      return ResultFactory.success<boolean>(true);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'FS_WRITE_FAILED',
        `写入二进制文件失败: ${filePath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Copy a regular file to a destination path. Parent directories of destPath
   * are created automatically. When overwrite=false an existing destination is
   * reported as FS_DEST_EXISTS.
   */
  public static async copyFile(
    srcPath: string,
    destPath: string,
    overwrite: boolean = true
  ): Promise<CoreResult<boolean>> {
    if (srcPath.length === 0 || destPath.length === 0) {
      return ResultFactory.failure<boolean>('FS_INVALID_PATH', '源路径或目标路径为空');
    }
    try {
      if (!FileSystemHelper.isFileSync(srcPath)) {
        return ResultFactory.failure<boolean>('FS_NOT_FOUND', `源文件不存在或不是普通文件: ${srcPath}`);
      }
      const normalizedSrc: string = PathUtils.normalize(srcPath);
      const normalizedDest: string = PathUtils.normalize(destPath);
      if (normalizedSrc === normalizedDest) {
        return ResultFactory.success<boolean>(true);
      }
      if (FileSystemHelper.existsSync(destPath)) {
        if (!overwrite) {
          return ResultFactory.failure<boolean>('FS_DEST_EXISTS', `目标文件已存在: ${destPath}`);
        }
        if (FileSystemHelper.isDirectorySync(destPath)) {
          return ResultFactory.failure<boolean>('FS_DEST_IS_DIRECTORY', `目标路径是目录: ${destPath}`);
        }
      }
      FileSystemHelper.ensureParentDirectorySync(destPath);
      await fs.copyFile(srcPath, destPath, 0);
      return ResultFactory.success<boolean>(true);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'FS_COPY_FAILED',
        `复制文件失败: ${srcPath} -> ${destPath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Move/rename a file. Falls back to copy + unlink when an atomic rename is
   * not possible. When overwrite=false an existing destination is reported as
   * FS_DEST_EXISTS.
   */
  public static async moveFile(
    srcPath: string,
    destPath: string,
    overwrite: boolean = true
  ): Promise<CoreResult<boolean>> {
    if (srcPath.length === 0 || destPath.length === 0) {
      return ResultFactory.failure<boolean>('FS_INVALID_PATH', '源路径或目标路径为空');
    }
    try {
      if (!FileSystemHelper.existsSync(srcPath)) {
        return ResultFactory.failure<boolean>('FS_NOT_FOUND', `源文件不存在: ${srcPath}`);
      }
      const normalizedSrc: string = PathUtils.normalize(srcPath);
      const normalizedDest: string = PathUtils.normalize(destPath);
      if (normalizedSrc === normalizedDest) {
        return ResultFactory.success<boolean>(true);
      }
      if (FileSystemHelper.existsSync(destPath)) {
        if (!overwrite) {
          return ResultFactory.failure<boolean>('FS_DEST_EXISTS', `目标文件已存在: ${destPath}`);
        }
        if (FileSystemHelper.isDirectorySync(destPath)) {
          return ResultFactory.failure<boolean>('FS_DEST_IS_DIRECTORY', `目标路径是目录: ${destPath}`);
        }
      }
      FileSystemHelper.ensureParentDirectorySync(destPath);

      try {
        fs.renameSync(srcPath, destPath);
        return ResultFactory.success<boolean>(true);
      } catch (renameError) {
        // Cross-device rename (or a platform refusing to replace an existing
        // file) falls back to copy + delete of the source.
      }

      if (FileSystemHelper.existsSync(destPath)) {
        if (FileSystemHelper.isDirectorySync(destPath)) {
          return ResultFactory.failure<boolean>('FS_DEST_IS_DIRECTORY', `目标路径是目录: ${destPath}`);
        }
        fs.unlinkSync(destPath);
      }
      fs.copyFileSync(srcPath, destPath, 0);
      fs.unlinkSync(srcPath);
      return ResultFactory.success<boolean>(true);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'FS_MOVE_FAILED',
        `移动文件失败: ${srcPath} -> ${destPath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Recursively delete a file or directory tree. Returns true when something
   * existed and was removed, false when the path did not exist.
   */
  public static async removeRecursive(path: string): Promise<CoreResult<boolean>> {
    if (path.length === 0) {
      return ResultFactory.failure<boolean>('FS_INVALID_PATH', '待删除路径为空');
    }
    try {
      const state: YieldState = { lastYield: Date.now() };
      const removed: boolean = await FileSystemHelper.removeRecursiveAsync(path, state);
      return ResultFactory.success<boolean>(removed);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'FS_REMOVE_FAILED',
        `递归删除失败: ${path}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * List direct child entry names of a directory, sorted lexicographically.
   */
  public static async listDir(dirPath: string): Promise<CoreResult<string[]>> {
    if (dirPath.length === 0) {
      return ResultFactory.failure<string[]>('FS_INVALID_PATH', '目录路径为空');
    }
    try {
      if (!FileSystemHelper.isDirectorySync(dirPath)) {
        return ResultFactory.failure<string[]>('FS_NOT_A_DIRECTORY', `路径不是目录或不存在: ${dirPath}`);
      }
      const names: string[] = fs.listFileSync(dirPath);
      names.sort();
      return ResultFactory.success<string[]>(names);
    } catch (error) {
      return ResultFactory.failure<string[]>(
        'FS_LIST_FAILED',
        `列出目录失败: ${dirPath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  /**
   * Return the size in bytes of a regular file.
   */
  public static async getFileSize(filePath: string): Promise<CoreResult<number>> {
    if (filePath.length === 0) {
      return ResultFactory.failure<number>('FS_INVALID_PATH', '文件路径为空');
    }
    try {
      if (!FileSystemHelper.existsSync(filePath)) {
        return ResultFactory.failure<number>('FS_NOT_FOUND', `文件不存在: ${filePath}`);
      }
      const stat: fs.Stat = fs.statSync(filePath);
      if (stat.isDirectory()) {
        return ResultFactory.failure<number>('FS_IS_DIRECTORY', `路径是目录而非文件: ${filePath}`);
      }
      return ResultFactory.success<number>(stat.size);
    } catch (error) {
      return ResultFactory.failure<number>(
        'FS_STAT_FAILED',
        `获取文件大小失败: ${filePath}`,
        FileSystemHelper.describeError(error as Object)
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  private static ensureParentDirectorySync(filePath: string): void {
    const parent: string = PathUtils.dirname(filePath);
    if (parent === '.' || parent === '/' || parent.length === 0) {
      return;
    }
    FileSystemHelper.ensureDirSync(parent);
  }

  private static yieldToEventLoop(): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout((): void => {
        resolve();
      }, 0);
    });
  }

  private static async removeRecursiveAsync(
    targetPath: string,
    state: YieldState
  ): Promise<boolean> {
    if (Date.now() - state.lastYield >= 16) {
      await FileSystemHelper.yieldToEventLoop();
      state.lastYield = Date.now();
    }
    if (!FileSystemHelper.existsSync(targetPath)) {
      return false;
    }
    let isDirectory: boolean = false;
    try {
      isDirectory = fs.lstatSync(targetPath).isDirectory();
    } catch (error) {
      isDirectory = false;
    }
    if (!isDirectory) {
      fs.unlinkSync(targetPath);
      return true;
    }
    const children: string[] = fs.listFileSync(targetPath);
    for (const child of children) {
      await FileSystemHelper.removeRecursiveAsync(PathUtils.join(targetPath, child), state);
    }
    fs.rmdirSync(targetPath);
    return true;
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
