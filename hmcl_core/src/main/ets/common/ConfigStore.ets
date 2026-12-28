import { BusinessError } from '@kit.BasicServicesKit';
import { CoreError, CoreResult, ResultFactory } from './CoreTypes';
import { FileSystemHelper } from './FileSystemHelper';
import { PureHashUtils } from './HashUtils';
import { PathUtils } from './PathUtils';

const CONFIG_DIR_NAME: string = 'hmcl_config';
const CONFIG_FILE_PREFIX: string = 'cfg_';
const CONFIG_FILE_SUFFIX: string = '.json';

interface ConfigFailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * Typed JSON persistence store bound to the application sandbox filesDir.
 *
 * Each logical key is stored as an individual JSON file under
 * `<filesDir>/hmcl_config/cfg_<sha1(key)>.json`. Hashing the key keeps file
 * names filesystem-safe and removes any path traversal surface. Writes go to a
 * temporary sibling file first and are then moved into place.
 *
 * Usage:
 *   const store = new ConfigStore(filesDir); // or store.bindFilesDir(filesDir)
 *   const settings = await store.getJson<LauncherSettings>('settings', defaults);
 *   await store.setJson<LauncherSettings>('settings', next);
 */
export class ConfigStore {
  private filesDir: string = '';
  private configDir: string = '';
  private initialized: boolean = false;
  private tempSequence: number = 0;

  public constructor(filesDir?: string) {
    if (filesDir !== undefined && filesDir.length > 0) {
      this.bindFilesDir(filesDir);
    }
  }

  /**
   * Bind the application filesDir (from UIAbility.context.filesDir). May be
   * called again to re-target the store; cached state is not persisted.
   */
  public bindFilesDir(filesDir: string): CoreResult<string> {
    const trimmed: string = filesDir.trim();
    if (trimmed.length === 0) {
      return ResultFactory.failure<string>('CONFIG_INVALID_FILES_DIR', '应用 filesDir 不能为空');
    }
    this.filesDir = PathUtils.normalize(trimmed);
    this.configDir = PathUtils.join(this.filesDir, CONFIG_DIR_NAME);
    this.initialized = true;
    return ResultFactory.success<string>(this.configDir);
  }

  public isInitialized(): boolean {
    return this.initialized;
  }

  public getFilesDir(): string {
    return this.filesDir;
  }

  public getConfigDir(): string {
    return this.configDir;
  }

  /**
   * Create the configuration directory if needed.
   */
  public async ensureReady(): Promise<CoreResult<boolean>> {
    if (!this.initialized) {
      return ResultFactory.failure<boolean>(
        'CONFIG_NOT_INITIALIZED',
        'ConfigStore 尚未绑定应用 filesDir'
      );
    }
    return await FileSystemHelper.ensureDir(this.configDir);
  }

  /**
   * Read a typed JSON value. Returns defaultValue when the key is absent.
   * Corrupt JSON or I/O failures are reported as CoreResult failure.
   */
  public async getJson<T>(key: string, defaultValue: T): Promise<CoreResult<T>> {
    const readResult: CoreResult<T | undefined> = await this.tryGetJson<T>(key);
    if (!readResult.ok) {
      if (readResult.error !== undefined) {
        return ResultFactory.failure<T>(
          readResult.error.code,
          readResult.error.message,
          readResult.error.detail
        );
      }
      return ResultFactory.failure<T>('CONFIG_READ_FAILED', '读取配置失败');
    }
    if (readResult.data === undefined) {
      return ResultFactory.success<T>(defaultValue);
    }
    return ResultFactory.success<T>(readResult.data);
  }

  /**
   * Read a typed JSON value. Missing keys yield success(undefined).
   */
  public async tryGetJson<T>(key: string): Promise<CoreResult<T | undefined>> {
    const validation: string = this.validateKey(key);
    if (validation.length > 0) {
      return ResultFactory.failure<T | undefined>('CONFIG_INVALID_KEY', validation);
    }
    if (!this.initialized) {
      return ResultFactory.failure<T | undefined>(
        'CONFIG_NOT_INITIALIZED',
        'ConfigStore 尚未绑定应用 filesDir'
      );
    }
    const targetPath: string = this.configFilePath(key);
    if (!FileSystemHelper.existsSync(targetPath)) {
      return ResultFactory.success<T | undefined>(undefined);
    }
    const readResult: CoreResult<string> = await FileSystemHelper.readText(targetPath);
    if (!readResult.ok || readResult.data === undefined) {
      if (readResult.error !== undefined) {
        return ResultFactory.failure<T | undefined>(
          readResult.error.code,
          readResult.error.message,
          readResult.error.detail
        );
      }
      return ResultFactory.failure<T | undefined>('CONFIG_READ_FAILED', '读取配置失败');
    }
    try {
      const parsed: T = JSON.parse(readResult.data) as T;
      return ResultFactory.success<T | undefined>(parsed);
    } catch (error) {
      return ResultFactory.failure<T | undefined>(
        'CONFIG_PARSE_FAILED',
        `配置 JSON 解析失败: ${key}`,
        ConfigStore.describeError(error as Object)
      );
    }
  }

  /**
   * Persist a typed JSON value under `key`. Writes are atomic through a
   * temporary sibling file followed by rename.
   */
  public async setJson<T>(key: string, value: T): Promise<CoreResult<boolean>> {
    const validation: string = this.validateKey(key);
    if (validation.length > 0) {
      return ResultFactory.failure<boolean>('CONFIG_INVALID_KEY', validation);
    }
    if (!this.initialized) {
      return ResultFactory.failure<boolean>(
        'CONFIG_NOT_INITIALIZED',
        'ConfigStore 尚未绑定应用 filesDir'
      );
    }
    const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(this.configDir);
    if (!dirResult.ok) {
      return ConfigStore.copyFailure<boolean>(dirResult, 'CONFIG_DIR_FAILED', '创建配置目录失败');
    }

    let serialized: string = '';
    try {
      serialized = JSON.stringify(value as Object);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'CONFIG_SERIALIZE_FAILED',
        `配置序列化失败: ${key}`,
        ConfigStore.describeError(error as Object)
      );
    }
    if (typeof serialized !== 'string') {
      return ResultFactory.failure<boolean>('CONFIG_SERIALIZE_FAILED', `配置值无法序列化: ${key}`);
    }

    const targetPath: string = this.configFilePath(key);
    this.tempSequence = this.tempSequence + 1;
    const tempPath: string = targetPath + '.tmp_' + Date.now().toString() + '_' +
      this.tempSequence.toString();

    const writeResult: CoreResult<boolean> = await FileSystemHelper.writeText(tempPath, serialized);
    if (!writeResult.ok) {
      await FileSystemHelper.removeRecursive(tempPath);
      return ConfigStore.copyFailure<boolean>(writeResult, 'CONFIG_WRITE_FAILED', `写入配置失败: ${key}`);
    }
    const moveResult: CoreResult<boolean> = await FileSystemHelper.moveFile(tempPath, targetPath, true);
    if (!moveResult.ok) {
      await FileSystemHelper.removeRecursive(tempPath);
      return ConfigStore.copyFailure<boolean>(moveResult, 'CONFIG_COMMIT_FAILED', `提交配置失败: ${key}`);
    }
    return ResultFactory.success<boolean>(true);
  }

  /**
   * Delete one stored key. Returns true when a file existed and was removed.
   */
  public async remove(key: string): Promise<CoreResult<boolean>> {
    const validation: string = this.validateKey(key);
    if (validation.length > 0) {
      return ResultFactory.failure<boolean>('CONFIG_INVALID_KEY', validation);
    }
    if (!this.initialized) {
      return ResultFactory.failure<boolean>(
        'CONFIG_NOT_INITIALIZED',
        'ConfigStore 尚未绑定应用 filesDir'
      );
    }
    const targetPath: string = this.configFilePath(key);
    if (!FileSystemHelper.existsSync(targetPath)) {
      return ResultFactory.success<boolean>(false);
    }
    return await FileSystemHelper.removeRecursive(targetPath);
  }

  /**
   * Check whether a key has a persisted value.
   */
  public async has(key: string): Promise<CoreResult<boolean>> {
    const validation: string = this.validateKey(key);
    if (validation.length > 0) {
      return ResultFactory.failure<boolean>('CONFIG_INVALID_KEY', validation);
    }
    if (!this.initialized) {
      return ResultFactory.failure<boolean>(
        'CONFIG_NOT_INITIALIZED',
        'ConfigStore 尚未绑定应用 filesDir'
      );
    }
    return ResultFactory.success<boolean>(FileSystemHelper.existsSync(this.configFilePath(key)));
  }

  /**
   * Remove every file in the configuration directory. Returns the removed count.
   */
  public async clear(): Promise<CoreResult<number>> {
    if (!this.initialized) {
      return ResultFactory.failure<number>(
        'CONFIG_NOT_INITIALIZED',
        'ConfigStore 尚未绑定应用 filesDir'
      );
    }
    if (!FileSystemHelper.existsSync(this.configDir)) {
      return ResultFactory.success<number>(0);
    }
    const listResult: CoreResult<string[]> = await FileSystemHelper.listDir(this.configDir);
    if (!listResult.ok || listResult.data === undefined) {
      return ConfigStore.copyFailure<number>(listResult, 'CONFIG_CLEAR_FAILED', '读取配置目录失败');
    }
    let removed: number = 0;
    for (const name of listResult.data) {
      const entryPath: string = PathUtils.join(this.configDir, name);
      const removeResult: CoreResult<boolean> = await FileSystemHelper.removeRecursive(entryPath);
      if (!removeResult.ok) {
        return ConfigStore.copyFailure<number>(removeResult, 'CONFIG_CLEAR_FAILED', '清理配置失败');
      }
      if (removeResult.data === true) {
        removed = removed + 1;
      }
    }
    return ResultFactory.success<number>(removed);
  }

  private validateKey(key: string): string {
    if (key.length === 0) {
      return '配置键不能为空';
    }
    return '';
  }

  private configFilePath(key: string): string {
    const digest: string = PureHashUtils.sha1Hex(PureHashUtils.utf8Encode(key));
    return PathUtils.join(this.configDir, CONFIG_FILE_PREFIX + digest + CONFIG_FILE_SUFFIX);
  }

  private static copyFailure<T>(
    source: ConfigFailureCarrier,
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
