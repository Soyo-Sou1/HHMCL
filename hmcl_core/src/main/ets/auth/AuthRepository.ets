import { ConfigStore } from '../common/ConfigStore';
import { CoreResult, ResultFactory } from '../common/CoreTypes';
import { HmclLogger } from '../common/HmclLogger';
import { AccountProfile, IAuthRepository } from './AuthModels';

export const ACCOUNTS_STORAGE_KEY: string = 'accounts_v1';

/**
 * Persistent account repository backed by ConfigStore.
 *
 * All read-modify-write operations are serialised through an internal promise
 * queue so concurrent calls cannot lose updates. The repository always returns
 * at most one account with selected=true: saving a selected account clears the
 * previous selection, setSelectedAccount() replaces it, and deleting the
 * selected account automatically selects the next available account.
 */
export class AuthRepository implements IAuthRepository {
  private readonly store: ConfigStore;
  private readonly storageKey: string;
  private operationTail: Promise<void> = Promise.resolve();

  /**
   * Accepts a prepared ConfigStore or an application filesDir string (which is
   * wrapped in a ConfigStore automatically).
   */
  public constructor(storeOrFilesDir: ConfigStore | string,
    storageKey: string = ACCOUNTS_STORAGE_KEY) {
    if (typeof storeOrFilesDir === 'string') {
      this.store = new ConfigStore(storeOrFilesDir);
    } else {
      this.store = storeOrFilesDir;
    }
    this.storageKey = storageKey.length > 0 ? storageKey : ACCOUNTS_STORAGE_KEY;
  }

  /**
   * Convenience factory for callers that only have Context.filesDir available.
   */
  public static create(filesDir: string): AuthRepository {
    return new AuthRepository(new ConfigStore(filesDir));
  }

  public listAccounts(): Promise<AccountProfile[]> {
    return this.runExclusive(async (): Promise<AccountProfile[]> => {
      const loaded: CoreResult<AccountProfile[]> = await this.loadAccounts();
      if (!loaded.ok || loaded.data === undefined) {
        AuthRepository.logReadFailure(loaded);
        return [];
      }
      const result: AccountProfile[] = [];
      for (const account of loaded.data) {
        result.push(AuthRepository.cloneProfile(account));
      }
      return result;
    });
  }

  /**
   * Insert a new account or overwrite the account with the same id. If the
   * incoming account is selected, the previous selection is cleared.
   */
  public saveAccount(account: AccountProfile): Promise<void> {
    return this.runExclusive(async (): Promise<void> => {
      if (account.id.length === 0) {
        HmclLogger.getInstance().error('AuthRepository', '拒绝保存缺少 id 的账号');
        return;
      }
      const loaded: CoreResult<AccountProfile[]> = await this.loadAccounts();
      if (!loaded.ok || loaded.data === undefined) {
        AuthRepository.logReadFailure(loaded);
        return;
      }
      const accounts: AccountProfile[] = loaded.data;
      const incoming: AccountProfile = AuthRepository.cloneProfile(account);
      const now: number = Date.now();
      let existingIndex: number = -1;
      for (let i = 0; i < accounts.length; i++) {
        if (accounts[i].id === incoming.id) {
          existingIndex = i;
          break;
        }
      }

      let createdAt: number = incoming.createdAt;
      if (existingIndex >= 0 && accounts[existingIndex].createdAt > 0) {
        createdAt = accounts[existingIndex].createdAt;
      }
      if (!(createdAt > 0)) {
        createdAt = now;
      }
      incoming.createdAt = createdAt;
      incoming.updatedAt = now;

      if (incoming.selected) {
        for (let i = 0; i < accounts.length; i++) {
          accounts[i].selected = false;
        }
      }
      if (existingIndex >= 0) {
        accounts[existingIndex] = incoming;
      } else {
        accounts.push(incoming);
      }
      const normalized: AccountProfile[] = AuthRepository.normalizeAccounts(accounts);
      const saved: CoreResult<boolean> =
        await this.store.setJson<AccountProfile[]>(this.storageKey, normalized);
      if (!saved.ok) {
        AuthRepository.logWriteFailure('保存账号', saved);
      }
    });
  }

  /**
   * Delete an account. When it was the selected account, the next account in
   * list order is selected automatically (wrapping to the first account).
   */
  public deleteAccount(accountId: string): Promise<void> {
    return this.runExclusive(async (): Promise<void> => {
      const loaded: CoreResult<AccountProfile[]> = await this.loadAccounts();
      if (!loaded.ok || loaded.data === undefined) {
        AuthRepository.logReadFailure(loaded);
        return;
      }
      const accounts: AccountProfile[] = loaded.data;
      let targetIndex: number = -1;
      for (let i = 0; i < accounts.length; i++) {
        if (accounts[i].id === accountId) {
          targetIndex = i;
          break;
        }
      }
      if (targetIndex < 0) {
        return;
      }
      const wasSelected: boolean = accounts[targetIndex].selected === true;
      accounts.splice(targetIndex, 1);
      if (wasSelected && accounts.length > 0) {
        for (let i = 0; i < accounts.length; i++) {
          accounts[i].selected = false;
        }
        const nextIndex: number = targetIndex < accounts.length ? targetIndex : 0;
        accounts[nextIndex].selected = true;
      }
      const normalized: AccountProfile[] = AuthRepository.normalizeAccounts(accounts);
      const saved: CoreResult<boolean> =
        await this.store.setJson<AccountProfile[]>(this.storageKey, normalized);
      if (!saved.ok) {
        AuthRepository.logWriteFailure('删除账号', saved);
      }
    });
  }

  /**
   * Select exactly one existing account. Unknown ids leave the selection
   * unchanged rather than silently clearing it.
   */
  public setSelectedAccount(accountId: string): Promise<void> {
    return this.runExclusive(async (): Promise<void> => {
      const loaded: CoreResult<AccountProfile[]> = await this.loadAccounts();
      if (!loaded.ok || loaded.data === undefined) {
        AuthRepository.logReadFailure(loaded);
        return;
      }
      const accounts: AccountProfile[] = loaded.data;
      let found: boolean = false;
      for (const account of accounts) {
        if (account.id === accountId) {
          found = true;
          break;
        }
      }
      if (!found) {
        HmclLogger.getInstance().warn('AuthRepository', `未找到要选中的账号: ${accountId}`);
        return;
      }
      for (const account of accounts) {
        account.selected = account.id === accountId;
      }
      const normalized: AccountProfile[] = AuthRepository.normalizeAccounts(accounts);
      const saved: CoreResult<boolean> =
        await this.store.setJson<AccountProfile[]>(this.storageKey, normalized);
      if (!saved.ok) {
        AuthRepository.logWriteFailure('切换选中账号', saved);
      }
    });
  }

  public getSelectedAccount(): Promise<AccountProfile | undefined> {
    return this.runExclusive(async (): Promise<AccountProfile | undefined> => {
      const loaded: CoreResult<AccountProfile[]> = await this.loadAccounts();
      if (!loaded.ok || loaded.data === undefined) {
        AuthRepository.logReadFailure(loaded);
        return undefined;
      }
      for (const account of loaded.data) {
        if (account.selected) {
          return AuthRepository.cloneProfile(account);
        }
      }
      return undefined;
    });
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  private runExclusive<T>(task: () => Promise<T>): Promise<T> {
    const result: Promise<T> = this.operationTail.then((): Promise<T> => task());
    // Keep the tail fulfilled regardless of task outcome so queued operations
    // never get stuck behind a rejected task.
    this.operationTail = result.then((): void => {
    }, (): void => {
    });
    return result;
  }

  private async loadAccounts(): Promise<CoreResult<AccountProfile[]>> {
    const readResult: CoreResult<AccountProfile[]> =
      await this.store.getJson<AccountProfile[]>(this.storageKey, []);
    if (!readResult.ok || readResult.data === undefined) {
      if (!readResult.ok) {
        return ResultFactory.failure<AccountProfile[]>(
          'AUTH_STORAGE_READ_FAILED',
          '读取账号存储失败',
          AuthRepository.describeCoreError(readResult)
        );
      }
      return ResultFactory.success<AccountProfile[]>([]);
    }
    if (!Array.isArray(readResult.data)) {
      return ResultFactory.failure<AccountProfile[]>(
        'AUTH_STORAGE_CORRUPT',
        '账号存储格式损坏：根节点应为账号数组'
      );
    }
    const loaded: AccountProfile[] = [];
    for (const raw of readResult.data) {
      if (raw === undefined || raw === null) {
        continue;
      }
      if (typeof raw.id !== 'string' || raw.id.length === 0 ||
        typeof raw.username !== 'string') {
        continue;
      }
      loaded.push(AuthRepository.cloneProfile(raw));
    }
    return ResultFactory.success<AccountProfile[]>(AuthRepository.normalizeAccounts(loaded));
  }

  /**
   * Deduplicates by account id and enforces at most one selected=true entry.
   */
  private static normalizeAccounts(accounts: AccountProfile[]): AccountProfile[] {
    const deduped: AccountProfile[] = [];
    for (const account of accounts) {
      const copy: AccountProfile = AuthRepository.cloneProfile(account);
      let existingIndex: number = -1;
      for (let i = 0; i < deduped.length; i++) {
        if (deduped[i].id === copy.id) {
          existingIndex = i;
          break;
        }
      }
      if (existingIndex >= 0) {
        deduped[existingIndex] = copy;
      } else {
        deduped.push(copy);
      }
    }
    let selectionFound: boolean = false;
    for (const account of deduped) {
      if (account.selected) {
        if (selectionFound) {
          account.selected = false;
        } else {
          selectionFound = true;
        }
      }
    }
    return deduped;
  }

  private static cloneProfile(account: AccountProfile): AccountProfile {
    const copy: AccountProfile = {
      id: account.id,
      type: account.type,
      username: account.username,
      uuid: account.uuid,
      accessToken: account.accessToken,
      selected: account.selected === true,
      createdAt: account.createdAt,
      updatedAt: account.updatedAt
    };
    if (account.refreshToken !== undefined) {
      copy.refreshToken = account.refreshToken;
    }
    if (account.tokenExpiresAt !== undefined) {
      copy.tokenExpiresAt = account.tokenExpiresAt;
    }
    if (account.msAuthMode !== undefined) {
      copy.msAuthMode = account.msAuthMode;
    }
    if (account.authServerUrl !== undefined) {
      copy.authServerUrl = account.authServerUrl;
    }
    if (account.skinUrl !== undefined) {
      copy.skinUrl = account.skinUrl;
    }
    if (account.capeUrl !== undefined) {
      copy.capeUrl = account.capeUrl;
    }
    return copy;
  }

  private static describeCoreError<T>(result: CoreResult<T>): string {
    const error = result.error;
    if (error === undefined) {
      return '未知存储错误';
    }
    if (error.detail !== undefined && error.detail.length > 0) {
      return `${error.message} (${error.detail})`;
    }
    return error.message;
  }

  private static logReadFailure(result: CoreResult<AccountProfile[]>): void {
    HmclLogger.getInstance().error(
      'AuthRepository',
      `读取账号存储失败: ${AuthRepository.describeCoreError(result)}`
    );
  }

  private static logWriteFailure(action: string, result: CoreResult<boolean>): void {
    HmclLogger.getInstance().error(
      'AuthRepository',
      `${action}失败: ${AuthRepository.describeCoreError(result)}`
    );
  }
}
