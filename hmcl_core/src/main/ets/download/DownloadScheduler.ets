import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  CancellationToken,
  CoreResult,
  ProgressListener,
  ProgressSnapshot,
  ResultFactory
} from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HashUtils } from '../common/HashUtils';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import {
  DownloadBatchReport,
  DownloadOptions,
  DownloadTaskItem,
  IDownloadScheduler
} from './DownloadModels';

const DEFAULT_TIMEOUT_MS: number = 30000;
const MIN_TIMEOUT_MS: number = 100;
const MAX_CONCURRENCY_LIMIT: number = 32;
const MAX_RETRIES_LIMIT: number = 20;
const RETRY_BASE_DELAY_MS: number = 400;
const RETRY_MAX_DELAY_MS: number = 5000;
const CANCEL_POLL_INTERVAL_MS: number = 80;
const CANCEL_RETRY_SLEEP_STEP_MS: number = 50;
const BATCH_PROGRESS_THROTTLE_MS: number = 150;
const SHA1_HEX_LENGTH: number = 40;
const HTTP_USER_AGENT: string = 'HHMCL/1.0.0 (HarmonyOS; Hello!Harmony Minecraft Launcher)';

enum TaskOutcomeKind {
  SUCCESS = 'success',
  SKIPPED = 'skipped',
  CANCELLED = 'cancelled',
  FAILED = 'failed'
}

interface TaskOutcome {
  kind: TaskOutcomeKind;
  path: string;
  message: string;
  bytes: number;
}

interface AttemptResult {
  ok: boolean;
  cancelled: boolean;
  retryable: boolean;
  bytesReceived: number;
  totalBytes: number;
  message: string;
}

interface ExistingFileCheck {
  valid: boolean;
  size: number;
}

interface BatchItemState {
  completedBytes: number;
  totalBytes: number;
  finished: boolean;
}

interface BatchCounters {
  nextIndex: number;
  succeeded: number;
  skipped: number;
  failedFlags: boolean[];
  lastYieldMs: number;
}

type AttemptProgressCallback = (
  receivedBytes: number,
  totalBytes: number,
  speedBytesPerSec: number,
  stage: string
) => void;

/**
 * Aggregates per-item progress into batch-level ProgressSnapshot callbacks.
 */
class BatchProgressTracker {
  private readonly batchId: string;
  private readonly batchTitle: string;
  private readonly states: BatchItemState[];
  private readonly listener: ProgressListener | undefined;
  private lastEmitTime: number = 0;
  private lastStage: string = '';
  private lastSampleTime: number = 0;
  private lastSampleBytes: number = 0;
  private smoothedSpeed: number = 0;
  private runningCompletedBytes: number = 0;
  private runningTotalBytes: number = 0;
  private runningCompletedItems: number = 0;

  public constructor(
    batchId: string,
    batchTitle: string,
    totalItems: number,
    listener: ProgressListener | undefined
  ) {
    this.batchId = batchId;
    this.batchTitle = batchTitle;
    this.listener = listener;
    this.states = [];
    for (let i = 0; i < totalItems; i++) {
      const state: BatchItemState = {
        completedBytes: 0,
        totalBytes: 0,
        finished: false
      };
      this.states.push(state);
    }
    this.lastSampleTime = Date.now();
  }

  public onItemProgress(index: number, snapshot: ProgressSnapshot): void {
    if (index < 0 || index >= this.states.length) {
      return;
    }
    const state: BatchItemState = this.states[index];
    if (snapshot.completedBytes > state.completedBytes) {
      this.runningCompletedBytes += snapshot.completedBytes - state.completedBytes;
      state.completedBytes = snapshot.completedBytes;
    }
    if (snapshot.totalBytes > state.totalBytes) {
      this.runningTotalBytes += snapshot.totalBytes - state.totalBytes;
      state.totalBytes = snapshot.totalBytes;
    }
    if (snapshot.finished && !state.finished) {
      this.runningCompletedItems += 1;
      state.finished = true;
    }
    this.refreshSpeed();
    const errorMessage: string = snapshot.errorMessage !== undefined ? snapshot.errorMessage : '';
    this.emit(false, false, snapshot.stage, errorMessage, false);
  }

  public forceItemFailure(index: number, message: string): void {
    if (index < 0 || index >= this.states.length) {
      return;
    }
    if (!this.states[index].finished) {
      this.runningCompletedItems += 1;
      this.states[index].finished = true;
    }
    this.emit(false, false, 'failed', message, true);
  }

  public emitFinal(cancelled: boolean, hasFailures: boolean, errorMessage: string): void {
    let stage: string = 'completed';
    let failed: boolean = hasFailures;
    if (cancelled) {
      stage = 'cancelled';
      failed = true;
    } else if (hasFailures) {
      stage = 'completed_with_errors';
    }
    this.emit(true, failed, stage, errorMessage, true);
  }

  private refreshSpeed(): void {
    const now: number = Date.now();
    const elapsed: number = now - this.lastSampleTime;
    if (elapsed < 200) {
      return;
    }
    const completed: number = this.runningCompletedBytes;
    const delta: number = completed - this.lastSampleBytes;
    if (delta >= 0) {
      const instant: number = (delta * 1000) / elapsed;
      if (this.smoothedSpeed === 0) {
        this.smoothedSpeed = instant;
      } else {
        this.smoothedSpeed = this.smoothedSpeed * 0.6 + instant * 0.4;
      }
    }
    this.lastSampleTime = now;
    this.lastSampleBytes = completed;
  }

  private emit(
    finished: boolean,
    failed: boolean,
    stage: string,
    errorMessage: string,
    force: boolean
  ): void {
    const listener: ProgressListener | undefined = this.listener;
    if (listener === undefined) {
      return;
    }
    const now: number = Date.now();
    if (!force && now - this.lastEmitTime < BATCH_PROGRESS_THROTTLE_MS) {
      return;
    }
    this.lastEmitTime = now;
    this.lastStage = stage;

    const completedBytes: number = this.runningCompletedBytes;
    const totalBytes: number = this.runningTotalBytes;
    const completedItems: number = this.runningCompletedItems;
    let percent: number = 0;
    if (finished && !failed) {
      percent = 100;
    } else if (totalBytes > 0) {
      percent = Math.min(100, Math.max(0, (completedBytes * 100) / totalBytes));
    }
    let speed: number = 0;
    if (!finished) {
      speed = this.smoothedSpeed;
    }
    const snapshot: ProgressSnapshot = {
      taskId: this.batchId,
      title: this.batchTitle,
      stage: stage,
      completedBytes: completedBytes,
      totalBytes: totalBytes,
      completedItems: completedItems,
      totalItems: this.states.length,
      speedBytesPerSec: speed,
      percent: percent,
      finished: finished,
      failed: failed,
      errorMessage: errorMessage.length > 0 ? errorMessage : undefined
    };
    try {
      listener(snapshot);
    } catch (error) {
      // UI listener failures must never abort downloads.
    }
  }
}

/**
 * Concurrent, resumable-safe download engine built on NetworkKit
 * HttpRequest.requestInStream and CoreFileKit fileIo.
 *
 * Each attempt writes to `<destination>.part`; only after optional size and
 * SHA-1 verification does the temporary file get atomically renamed onto the
 * destination. Existing files with matching size/SHA-1 are skipped.
 */
export class DownloadScheduler implements IDownloadScheduler {
  public constructor() {
  }

  public async downloadFile(
    item: DownloadTaskItem,
    options: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<string>> {
    let outcome: TaskOutcome;
    try {
      outcome = await this.executeTask(item, options, token, onProgress);
    } catch (error) {
      const message: string = `下载任务异常: ${DownloadScheduler.describeError(error as Object)}`;
      HmclLogger.getInstance().error('DownloadScheduler', message);
      return ResultFactory.failure<string>('DOWNLOAD_FAILED', message, item.destinationPath);
    }
    if (outcome.kind === TaskOutcomeKind.SUCCESS || outcome.kind === TaskOutcomeKind.SKIPPED) {
      return ResultFactory.success<string>(outcome.path);
    }
    if (outcome.kind === TaskOutcomeKind.CANCELLED) {
      const cancelMessage: string = outcome.message.length > 0 ? outcome.message : '下载已取消';
      return ResultFactory.failure<string>('DOWNLOAD_CANCELLED', cancelMessage, outcome.path);
    }
    return ResultFactory.failure<string>('DOWNLOAD_FAILED', outcome.message, outcome.path);
  }

  public async downloadBatch(
    batchId: string,
    batchTitle: string,
    items: DownloadTaskItem[],
    options: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<CoreResult<DownloadBatchReport>> {
    const safeOptions: DownloadOptions = DownloadScheduler.sanitizeOptions(options);
    const safeBatchId: string = batchId.trim().length > 0 ? batchId : `download-batch-${Date.now()}`;
    const safeTitle: string = batchTitle.trim().length > 0 ? batchTitle : safeBatchId;
    const tracker: BatchProgressTracker =
      new BatchProgressTracker(safeBatchId, safeTitle, items.length, onProgress);

    if (token !== undefined && token.isCancelled()) {
      tracker.emitFinal(true, true, '下载已取消');
      return ResultFactory.failure<DownloadBatchReport>('DOWNLOAD_CANCELLED', '下载已取消');
    }
    if (items.length === 0) {
      tracker.emitFinal(false, false, '');
      const emptyReport: DownloadBatchReport = {
        totalFiles: 0,
        succeededFiles: 0,
        skippedFiles: 0,
        failedItems: []
      };
      return ResultFactory.success<DownloadBatchReport>(emptyReport);
    }

    const counters: BatchCounters = {
      nextIndex: 0,
      succeeded: 0,
      skipped: 0,
      failedFlags: [],
      lastYieldMs: Date.now()
    };
    for (let i = 0; i < items.length; i++) {
      counters.failedFlags.push(false);
    }
    const workerCount: number = Math.min(safeOptions.maxConcurrency, items.length);
    const workers: Promise<void>[] = [];
    for (let i = 0; i < workerCount; i++) {
      workers.push(this.runBatchWorker(items, safeOptions, token, tracker, counters));
    }
    try {
      await Promise.all(workers);
    } catch (error) {
      HmclLogger.getInstance().error(
        'DownloadScheduler',
        `批处理工作线程异常: ${DownloadScheduler.describeError(error as Object)}`
      );
    }

    if (token !== undefined && token.isCancelled()) {
      tracker.emitFinal(true, true, '下载已取消');
      return ResultFactory.failure<DownloadBatchReport>('DOWNLOAD_CANCELLED', '下载已取消');
    }

    const failedItems: DownloadTaskItem[] = [];
    for (let i = 0; i < items.length; i++) {
      if (counters.failedFlags[i]) {
        failedItems.push(items[i]);
      }
    }
    const hasFailures: boolean = failedItems.length > 0;
    const finalMessage: string = hasFailures ? `${failedItems.length} 个文件下载失败` : '';
    tracker.emitFinal(false, hasFailures, finalMessage);
    const report: DownloadBatchReport = {
      totalFiles: items.length,
      succeededFiles: counters.succeeded,
      skippedFiles: counters.skipped,
      failedItems: failedItems
    };
    if (hasFailures) {
      HmclLogger.getInstance().warn(
        'DownloadScheduler',
        `批次 "${safeTitle}" 结束: 成功 ${counters.succeeded}, 跳过 ${counters.skipped}, 失败 ${failedItems.length}`
      );
    } else {
      HmclLogger.getInstance().info(
        'DownloadScheduler',
        `批次 "${safeTitle}" 完成: 成功 ${counters.succeeded}, 跳过 ${counters.skipped}`
      );
    }
    return ResultFactory.success<DownloadBatchReport>(report);
  }

  // ---------------------------------------------------------------------------
  // Batch worker pool
  // ---------------------------------------------------------------------------

  private async runBatchWorker(
    items: DownloadTaskItem[],
    options: DownloadOptions,
    token: CancellationToken | undefined,
    tracker: BatchProgressTracker,
    counters: BatchCounters
  ): Promise<void> {
    while (true) {
      if (token !== undefined && token.isCancelled()) {
        return;
      }
      const index: number = counters.nextIndex;
      if (index >= items.length) {
        return;
      }
      counters.nextIndex = index + 1;
      const item: DownloadTaskItem = items[index];
      let outcome: TaskOutcome;
      try {
        const listener: ProgressListener = (snapshot: ProgressSnapshot): void => {
          tracker.onItemProgress(index, snapshot);
        };
        outcome = await this.executeTask(item, options, token, listener);
      } catch (error) {
        const message: string = DownloadScheduler.describeError(error as Object);
        outcome = {
          kind: TaskOutcomeKind.FAILED,
          path: item.destinationPath,
          message: message,
          bytes: 0
        };
        tracker.forceItemFailure(index, message);
      }
      if (outcome.kind === TaskOutcomeKind.SUCCESS) {
        counters.succeeded += 1;
      } else if (outcome.kind === TaskOutcomeKind.SKIPPED) {
        counters.skipped += 1;
      } else if (outcome.kind === TaskOutcomeKind.FAILED) {
        counters.failedFlags[index] = true;
      }
      if (Date.now() - counters.lastYieldMs >= 16) {
        await DownloadScheduler.yieldToEventLoop();
        counters.lastYieldMs = Date.now();
      }
    }
  }

  private static yieldToEventLoop(): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout((): void => {
        resolve();
      }, 0);
    });
  }

  // ---------------------------------------------------------------------------
  // Single task orchestration: skip check, URL fallback, retry, verify, commit
  // ---------------------------------------------------------------------------

  private async executeTask(
    item: DownloadTaskItem,
    rawOptions: DownloadOptions,
    token?: CancellationToken,
    onProgress?: ProgressListener
  ): Promise<TaskOutcome> {
    const options: DownloadOptions = DownloadScheduler.sanitizeOptions(rawOptions);
    const destinationRaw: string = item.destinationPath.trim();
    const taskId: string = item.id.length > 0
      ? item.id
      : (destinationRaw.length > 0 ? destinationRaw : 'download');
    const destinationPath: string = destinationRaw.length > 0
      ? PathUtils.normalize(destinationRaw)
      : '';
    const title: string = destinationPath.length > 0
      ? PathUtils.basename(destinationPath)
      : taskId;
    let terminalEmitted: boolean = false;
    const emit = (
      stage: string,
      completedBytes: number,
      totalBytes: number,
      speedBytesPerSec: number,
      finished: boolean,
      failed: boolean,
      errorMessage: string
    ): void => {
      if (finished) {
        if (terminalEmitted) {
          return;
        }
        terminalEmitted = true;
      }
      DownloadScheduler.emitSnapshot(
        onProgress,
        taskId,
        title,
        stage,
        completedBytes,
        totalBytes,
        finished ? 1 : 0,
        1,
        speedBytesPerSec,
        finished,
        failed,
        errorMessage
      );
    };

    if (destinationPath.length === 0 || destinationPath === '/' || destinationPath.endsWith('/')) {
      const message: string = '下载任务 destinationPath 非法';
      emit('failed', 0, 0, 0, true, true, message);
      return { kind: TaskOutcomeKind.FAILED, path: destinationPath, message: message, bytes: 0 };
    }
    const expectedSha1Raw: string = item.expectedSha1 !== undefined
      ? item.expectedSha1.trim().toLowerCase()
      : '';
    if (expectedSha1Raw.length > 0 && !DownloadScheduler.isValidSha1(expectedSha1Raw)) {
      const message: string = `expectedSha1 格式非法: ${item.expectedSha1}`;
      emit('failed', 0, 0, 0, true, true, message);
      return { kind: TaskOutcomeKind.FAILED, path: destinationPath, message: message, bytes: 0 };
    }
    let expectedSize: number = -1;
    if (item.expectedSize !== undefined && item.expectedSize >= 0) {
      expectedSize = Math.floor(item.expectedSize);
    }
    const urls: string[] = DownloadScheduler.collectCandidateUrls(item);
    if (urls.length === 0) {
      const message: string = '下载任务没有可用的 http/https URL';
      emit('failed', 0, expectedSize >= 0 ? expectedSize : 0, 0, true, true, message);
      return { kind: TaskOutcomeKind.FAILED, path: destinationPath, message: message, bytes: 0 };
    }
    if (token !== undefined && token.isCancelled()) {
      const message: string = '下载已取消';
      emit('cancelled', 0, expectedSize >= 0 ? expectedSize : 0, 0, true, true, message);
      return { kind: TaskOutcomeKind.CANCELLED, path: destinationPath, message: message, bytes: 0 };
    }

    const initialTotal: number = expectedSize >= 0 ? expectedSize : 0;
    emit('starting', 0, initialTotal, 0, false, false, '');

    // Instant-skip: an existing file is accepted only when size (if provided)
    // and SHA-1 (when verification is enabled and a hash was provided) match.
    const existing: ExistingFileCheck = await this.checkExistingFile(
      destinationPath,
      expectedSha1Raw,
      expectedSize,
      options.verifySha1
    );
    if (existing.valid) {
      const skipTotal: number = expectedSize >= 0 ? expectedSize : existing.size;
      emit('skipped', existing.size, skipTotal, 0, true, false, '');
      return {
        kind: TaskOutcomeKind.SKIPPED,
        path: destinationPath,
        message: '已存在且校验通过',
        bytes: existing.size
      };
    }

    const parentDir: string = PathUtils.dirname(destinationPath);
    if (parentDir !== '.' && parentDir !== '/' && parentDir.length > 0) {
      const dirResult: CoreResult<boolean> = await FileSystemHelper.ensureDir(parentDir);
      if (!dirResult.ok) {
        const message: string =
          `无法创建目标目录: ${parentDir} (${DownloadScheduler.errorText(dirResult)})`;
        emit('failed', 0, initialTotal, 0, true, true, message);
        return { kind: TaskOutcomeKind.FAILED, path: destinationPath, message: message, bytes: 0 };
      }
    }

    const partPath: string = destinationPath + '.part';
    const failureNotes: string[] = [];
    let lastErrorMessage: string = '所有下载地址均失败';

    for (let urlIndex = 0; urlIndex < urls.length; urlIndex++) {
      const url: string = urls[urlIndex];
      for (let attemptIndex = 0; attemptIndex <= options.maxRetries; attemptIndex++) {
        if (token !== undefined && token.isCancelled()) {
          DownloadScheduler.removeFileQuietly(partPath);
          const message: string = '下载已取消';
          emit('cancelled', 0, initialTotal, 0, true, true, message);
          return {
            kind: TaskOutcomeKind.CANCELLED,
            path: destinationPath,
            message: message,
            bytes: 0
          };
        }
        emit('downloading', 0, initialTotal, 0, false, false, '');
        const progressCallback: AttemptProgressCallback = (
          receivedBytes: number,
          totalBytes: number,
          speedBytesPerSec: number,
          stage: string
        ): void => {
          emit(stage, receivedBytes, totalBytes, speedBytesPerSec, false, false, '');
        };
        const attemptResult: AttemptResult = await this.attemptDownload(
          url,
          partPath,
          expectedSize,
          options.timeoutMs,
          token,
          progressCallback
        );

        if (attemptResult.cancelled || (token !== undefined && token.isCancelled())) {
          DownloadScheduler.removeFileQuietly(partPath);
          const message: string = '下载已取消';
          emit('cancelled', 0, initialTotal, 0, true, true, message);
          return {
            kind: TaskOutcomeKind.CANCELLED,
            path: destinationPath,
            message: message,
            bytes: 0
          };
        }

        if (attemptResult.ok) {
          let verificationError: string = '';
          if (options.verifySha1 && expectedSha1Raw.length > 0) {
            const verifyTotal: number = attemptResult.totalBytes > 0
              ? attemptResult.totalBytes
              : attemptResult.bytesReceived;
            emit('verifying', attemptResult.bytesReceived, verifyTotal, 0, false, false, '');
            const hashResult: CoreResult<string> = await HashUtils.sha1File(partPath);
            if (!hashResult.ok || hashResult.data === undefined) {
              verificationError =
                `SHA-1 校验失败: ${DownloadScheduler.errorText(hashResult)}`;
            } else if (hashResult.data.toLowerCase() !== expectedSha1Raw) {
              verificationError =
                `SHA-1 不匹配: 期望 ${expectedSha1Raw}, 实际 ${hashResult.data.toLowerCase()}`;
            }
            if (token !== undefined && token.isCancelled()) {
              DownloadScheduler.removeFileQuietly(partPath);
              const message: string = '下载已取消';
              emit('cancelled', 0, initialTotal, 0, true, true, message);
              return {
                kind: TaskOutcomeKind.CANCELLED,
                path: destinationPath,
                message: message,
                bytes: 0
              };
            }
          }

          if (verificationError.length === 0) {
            const commitResult: CoreResult<boolean> = this.commitPartFile(partPath, destinationPath);
            if (commitResult.ok) {
              const finalBytes: number = attemptResult.bytesReceived;
              emit('completed', finalBytes, finalBytes, 0, true, false, '');
              return {
                kind: TaskOutcomeKind.SUCCESS,
                path: destinationPath,
                message: '下载完成',
                bytes: finalBytes
              };
            }
            DownloadScheduler.removeFileQuietly(partPath);
            const commitMessage: string =
              `重命名临时文件失败: ${DownloadScheduler.errorText(commitResult)}`;
            HmclLogger.getInstance().error('DownloadScheduler', `${commitMessage} (${destinationPath})`);
            emit(
              'failed',
              attemptResult.bytesReceived,
              attemptResult.totalBytes > 0 ? attemptResult.totalBytes : attemptResult.bytesReceived,
              0,
              true,
              true,
              commitMessage
            );
            return {
              kind: TaskOutcomeKind.FAILED,
              path: destinationPath,
              message: commitMessage,
              bytes: 0
            };
          }

          // Downloaded content failed verification: discard the .part and retry.
          DownloadScheduler.removeFileQuietly(partPath);
          lastErrorMessage = verificationError;
          if (attemptIndex < options.maxRetries) {
            emit('retrying', 0, initialTotal, 0, false, false, verificationError);
            const waited: boolean = await this.waitWithCancellation(
              this.computeBackoffDelay(attemptIndex + 1),
              token
            );
            if (!waited) {
              DownloadScheduler.removeFileQuietly(partPath);
              const message: string = '下载已取消';
              emit('cancelled', 0, initialTotal, 0, true, true, message);
              return {
                kind: TaskOutcomeKind.CANCELLED,
                path: destinationPath,
                message: message,
                bytes: 0
              };
            }
            continue;
          }
          failureNotes.push(`${url} -> ${verificationError}`);
          break;
        }

        // Network / HTTP / disk attempt failed.
        DownloadScheduler.removeFileQuietly(partPath);
        lastErrorMessage = attemptResult.message;
        const canRetry: boolean = attemptResult.retryable && attemptIndex < options.maxRetries;
        if (canRetry) {
          emit('retrying', 0, initialTotal, 0, false, false, lastErrorMessage);
          const waited: boolean = await this.waitWithCancellation(
            this.computeBackoffDelay(attemptIndex + 1),
            token
          );
          if (!waited) {
            DownloadScheduler.removeFileQuietly(partPath);
            const message: string = '下载已取消';
            emit('cancelled', 0, initialTotal, 0, true, true, message);
            return {
              kind: TaskOutcomeKind.CANCELLED,
              path: destinationPath,
              message: message,
              bytes: 0
            };
          }
          continue;
        }
        failureNotes.push(`${url} -> ${lastErrorMessage}`);
        break;
      }
    }

    DownloadScheduler.removeFileQuietly(partPath);
    const finalMessage: string = failureNotes.length > 0
      ? `所有下载地址均失败: ${failureNotes.join('; ')}`
      : lastErrorMessage;
    HmclLogger.getInstance().error('DownloadScheduler', `下载失败: ${destinationPath} (${finalMessage})`);
    emit('failed', 0, initialTotal, 0, true, true, finalMessage);
    return {
      kind: TaskOutcomeKind.FAILED,
      path: destinationPath,
      message: finalMessage,
      bytes: 0
    };
  }

  private async checkExistingFile(
    destinationPath: string,
    expectedSha1: string,
    expectedSize: number,
    verifySha1: boolean
  ): Promise<ExistingFileCheck> {
    if (!FileSystemHelper.existsSync(destinationPath) ||
      !FileSystemHelper.isFileSync(destinationPath)) {
      return { valid: false, size: 0 };
    }
    const sizeResult: CoreResult<number> = await FileSystemHelper.getFileSize(destinationPath);
    if (!sizeResult.ok || sizeResult.data === undefined) {
      return { valid: false, size: 0 };
    }
    const size: number = sizeResult.data;
    if (expectedSize >= 0 && size !== expectedSize) {
      return { valid: false, size: size };
    }
    if (verifySha1 && expectedSha1.length > 0) {
      const hashResult: CoreResult<string> = await HashUtils.sha1File(destinationPath);
      if (!hashResult.ok || hashResult.data === undefined) {
        return { valid: false, size: size };
      }
      if (hashResult.data.toLowerCase() !== expectedSha1) {
        return { valid: false, size: size };
      }
    }
    return { valid: true, size: size };
  }

  // ---------------------------------------------------------------------------
  // Streaming HTTP attempt
  // ---------------------------------------------------------------------------

  private async attemptDownload(
    url: string,
    partPath: string,
    expectedSize: number,
    timeoutMs: number,
    token?: CancellationToken,
    progress?: AttemptProgressCallback
  ): Promise<AttemptResult> {
    return new Promise<AttemptResult>((resolve: (value: AttemptResult) => void) => {
      if (token !== undefined && token.isCancelled()) {
        resolve(this.cancelledAttempt(0, expectedSize));
        return;
      }

      let fd: number = -1;
      try {
        const opened: fs.File = fs.openSync(
          partPath,
          fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
        );
        fd = opened.fd;
      } catch (error) {
        resolve({
          ok: false,
          cancelled: false,
          retryable: false,
          bytesReceived: 0,
          totalBytes: expectedSize >= 0 ? expectedSize : 0,
          message: `无法创建临时文件 ${partPath}: ${DownloadScheduler.describeError(error as Object)}`
        });
        return;
      }

      let fdClosed: boolean = false;
      const closeFd = (): void => {
        if (fdClosed) {
          return;
        }
        fdClosed = true;
        try {
          fs.closeSync(fd);
        } catch (error) {
          // Closing the descriptor is best effort.
        }
      };

      let requestHolder: http.HttpRequest | undefined = undefined;
      try {
        requestHolder = http.createHttp();
      } catch (error) {
        closeFd();
        resolve({
          ok: false,
          cancelled: false,
          retryable: true,
          bytesReceived: 0,
          totalBytes: expectedSize >= 0 ? expectedSize : 0,
          message: `创建 HTTP 请求失败: ${DownloadScheduler.describeError(error as Object)}`
        });
        return;
      }
      if (requestHolder === undefined) {
        closeFd();
        resolve({
          ok: false,
          cancelled: false,
          retryable: true,
          bytesReceived: 0,
          totalBytes: expectedSize >= 0 ? expectedSize : 0,
          message: '创建 HTTP 请求失败: HttpRequest 为空'
        });
        return;
      }
      const httpRequest: http.HttpRequest = requestHolder;

      let terminal: boolean = false;
      let cancelTimerId: number = -1;
      let receivedBytes: number = 0;
      let httpTotalBytes: number = 0;
      let requestFinished: boolean = false;
      let dataEnded: boolean = false;
      let statusCode: number = -1;
      let writeFailureMessage: string = '';
      const attemptStartMs: number = Date.now();

      const resolveTotal = (): number => {
        return DownloadScheduler.resolveAttemptTotal(expectedSize, httpTotalBytes);
      };

      const finish = (result: AttemptResult): void => {
        if (terminal) {
          return;
        }
        terminal = true;
        if (cancelTimerId >= 0) {
          clearInterval(cancelTimerId);
          cancelTimerId = -1;
        }
        closeFd();
        try {
          httpRequest.destroy();
        } catch (error) {
          // Request is already being torn down.
        }
        resolve(result);
      };

      const finishCancelled = (): void => {
        finish({
          ok: false,
          cancelled: true,
          retryable: false,
          bytesReceived: receivedBytes,
          totalBytes: resolveTotal(),
          message: '下载已取消'
        });
      };

      const completeIfReady = (): void => {
        if (terminal || !requestFinished) {
          return;
        }
        if (statusCode < 200 || statusCode >= 300) {
          finish({
            ok: false,
            cancelled: false,
            retryable: DownloadScheduler.isRetryableHttpStatus(statusCode),
            bytesReceived: receivedBytes,
            totalBytes: resolveTotal(),
            message: `HTTP ${statusCode}`
          });
          return;
        }
        if (!dataEnded) {
          return;
        }
        if (token !== undefined && token.isCancelled()) {
          finishCancelled();
          return;
        }
        if (writeFailureMessage.length > 0) {
          finish({
            ok: false,
            cancelled: false,
            retryable: false,
            bytesReceived: receivedBytes,
            totalBytes: resolveTotal(),
            message: writeFailureMessage
          });
          return;
        }
        if (receivedBytes === 0 && expectedSize !== 0) {
          finish({
            ok: false,
            cancelled: false,
            retryable: true,
            bytesReceived: 0,
            totalBytes: resolveTotal(),
            message: '服务器返回空响应 (0 字节)'
          });
          return;
        }
        if (expectedSize >= 0 && receivedBytes !== expectedSize) {
          finish({
            ok: false,
            cancelled: false,
            retryable: true,
            bytesReceived: receivedBytes,
            totalBytes: resolveTotal(),
            message: `文件大小不匹配: 期望 ${expectedSize} 字节, 实际 ${receivedBytes} 字节`
          });
          return;
        }
        try {
          fs.fsyncSync(fd);
        } catch (error) {
          finish({
            ok: false,
            cancelled: false,
            retryable: false,
            bytesReceived: receivedBytes,
            totalBytes: resolveTotal(),
            message: `刷新临时文件失败: ${DownloadScheduler.describeError(error as Object)}`
          });
          return;
        }
        finish({
          ok: true,
          cancelled: false,
          retryable: false,
          bytesReceived: receivedBytes,
          totalBytes: receivedBytes,
          message: ''
        });
      };

      const onDataReceive = (data: ArrayBuffer): void => {
        if (terminal) {
          return;
        }
        if (token !== undefined && token.isCancelled()) {
          finishCancelled();
          return;
        }
        if (writeFailureMessage.length > 0) {
          return;
        }
        try {
          let offset: number = 0;
          while (offset < data.byteLength) {
            const remaining: ArrayBuffer = offset === 0 ? data : data.slice(offset);
            const written: number = fs.writeSync(fd, remaining);
            if (written <= 0) {
              throw new Error('写入返回 0 字节');
            }
            offset += written;
          }
          receivedBytes += data.byteLength;
        } catch (error) {
          writeFailureMessage =
            `写入临时文件失败: ${DownloadScheduler.describeError(error as Object)}`;
          finish({
            ok: false,
            cancelled: false,
            retryable: false,
            bytesReceived: receivedBytes,
            totalBytes: resolveTotal(),
            message: writeFailureMessage
          });
          return;
        }
        const elapsedMs: number = Date.now() - attemptStartMs;
        let speed: number = 0;
        if (elapsedMs > 0) {
          speed = Math.floor((receivedBytes * 1000) / elapsedMs);
        }
        if (progress !== undefined) {
          try {
            progress(receivedBytes, resolveTotal(), speed, 'downloading');
          } catch (error) {
            // Progress listener failures must not break the transfer.
          }
        }
      };

      const onDataReceiveProgress = (info: http.DataReceiveProgressInfo): void => {
        if (terminal) {
          return;
        }
        if (info.totalSize > 0 && httpTotalBytes <= 0) {
          httpTotalBytes = info.totalSize;
        }
        if (token !== undefined && token.isCancelled()) {
          finishCancelled();
        }
      };

      const onRequestFailure = (error: BusinessError): void => {
        if (terminal) {
          return;
        }
        requestFinished = true;
        if (token !== undefined && token.isCancelled()) {
          finishCancelled();
          return;
        }
        finish({
          ok: false,
          cancelled: false,
          retryable: true,
          bytesReceived: receivedBytes,
          totalBytes: resolveTotal(),
          message: `网络请求失败: ${DownloadScheduler.describeError(error as Object)}`
        });
      };

      try {
        httpRequest.on('dataReceive', (data: ArrayBuffer): void => {
          onDataReceive(data);
        });
        httpRequest.on('dataReceiveProgress', (info: http.DataReceiveProgressInfo): void => {
          onDataReceiveProgress(info);
        });
        httpRequest.on('dataEnd', (): void => {
          if (terminal) {
            return;
          }
          dataEnded = true;
          completeIfReady();
        });
      } catch (error) {
        finish({
          ok: false,
          cancelled: false,
          retryable: true,
          bytesReceived: 0,
          totalBytes: resolveTotal(),
          message: `订阅 HTTP 事件失败: ${DownloadScheduler.describeError(error as Object)}`
        });
        return;
      }

      if (token !== undefined) {
        cancelTimerId = setInterval((): void => {
          if (terminal) {
            return;
          }
          if (token.isCancelled()) {
            finishCancelled();
          }
        }, CANCEL_POLL_INTERVAL_MS);
      }

      if (token !== undefined && token.isCancelled()) {
        finishCancelled();
        return;
      }

      const headers: Record<string, string> = {
        'User-Agent': HTTP_USER_AGENT,
        'Accept-Encoding': 'identity'
      };
      const requestOptions: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs,
        usingCache: false,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      try {
        httpRequest.requestInStream(url, requestOptions).then((code: number): void => {
          if (terminal) {
            return;
          }
          statusCode = code;
          requestFinished = true;
          completeIfReady();
        }).catch((error: BusinessError): void => {
          onRequestFailure(error);
        });
      } catch (error) {
        onRequestFailure(error as BusinessError);
      }
    });
  }

  private cancelledAttempt(bytesReceived: number, expectedSize: number): AttemptResult {
    return {
      ok: false,
      cancelled: true,
      retryable: false,
      bytesReceived: bytesReceived,
      totalBytes: expectedSize >= 0 ? expectedSize : 0,
      message: '下载已取消'
    };
  }

  // ---------------------------------------------------------------------------
  // Commit / cleanup / retry helpers
  // ---------------------------------------------------------------------------

  private commitPartFile(partPath: string, destinationPath: string): CoreResult<boolean> {
    try {
      // POSIX rename in the same directory is atomic and replaces an existing
      // destination file, so readers never observe a partially written file.
      fs.renameSync(partPath, destinationPath);
      return ResultFactory.success<boolean>(true);
    } catch (error) {
      return ResultFactory.failure<boolean>(
        'DOWNLOAD_COMMIT_FAILED',
        '重命名临时文件失败',
        DownloadScheduler.describeError(error as Object)
      );
    }
  }

  private static removeFileQuietly(filePath: string): void {
    try {
      if (fs.accessSync(filePath)) {
        fs.unlinkSync(filePath);
      }
    } catch (error) {
      // Best-effort cleanup of stale .part files.
    }
  }

  private async waitWithCancellation(delayMs: number, token?: CancellationToken): Promise<boolean> {
    if (delayMs <= 0) {
      return !(token !== undefined && token.isCancelled());
    }
    let remaining: number = delayMs;
    while (remaining > 0) {
      if (token !== undefined && token.isCancelled()) {
        return false;
      }
      const slice: number = remaining > CANCEL_RETRY_SLEEP_STEP_MS
        ? CANCEL_RETRY_SLEEP_STEP_MS
        : remaining;
      await new Promise<void>((resolve) => {
        setTimeout((): void => {
          resolve();
        }, slice);
      });
      remaining -= slice;
    }
    return !(token !== undefined && token.isCancelled());
  }

  private computeBackoffDelay(retryNumber: number): number {
    const exponent: number = retryNumber > 1 ? retryNumber - 1 : 0;
    const delay: number = Math.floor(RETRY_BASE_DELAY_MS * Math.pow(2, exponent));
    if (delay > RETRY_MAX_DELAY_MS) {
      return RETRY_MAX_DELAY_MS;
    }
    return delay;
  }

  // ---------------------------------------------------------------------------
  // Static validation / utility helpers
  // ---------------------------------------------------------------------------

  private static sanitizeOptions(options: DownloadOptions): DownloadOptions {
    let concurrency: number = Math.floor(options.maxConcurrency);
    if (!(concurrency >= 1)) {
      concurrency = 1;
    }
    if (concurrency > MAX_CONCURRENCY_LIMIT) {
      concurrency = MAX_CONCURRENCY_LIMIT;
    }
    let retries: number = Math.floor(options.maxRetries);
    if (!(retries >= 0)) {
      retries = 0;
    }
    if (retries > MAX_RETRIES_LIMIT) {
      retries = MAX_RETRIES_LIMIT;
    }
    let timeoutMs: number = Math.floor(options.timeoutMs);
    if (!(timeoutMs >= MIN_TIMEOUT_MS)) {
      timeoutMs = DEFAULT_TIMEOUT_MS;
    }
    const verifySha1: boolean = options.verifySha1 === true;
    const sanitized: DownloadOptions = {
      maxConcurrency: concurrency,
      maxRetries: retries,
      timeoutMs: timeoutMs,
      verifySha1: verifySha1
    };
    return sanitized;
  }

  private static collectCandidateUrls(item: DownloadTaskItem): string[] {
    const urls: string[] = [];
    DownloadScheduler.appendUniqueUrl(urls, item.url);
    if (item.fallbackUrls !== undefined) {
      for (const fallbackUrl of item.fallbackUrls) {
        DownloadScheduler.appendUniqueUrl(urls, fallbackUrl);
      }
    }
    return urls;
  }

  private static appendUniqueUrl(urls: string[], candidate: string): void {
    const trimmed: string = candidate.trim();
    if (trimmed.length === 0) {
      return;
    }
    const lower: string = trimmed.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return;
    }
    if (urls.indexOf(trimmed) >= 0) {
      return;
    }
    urls.push(trimmed);
  }

  private static isValidSha1(value: string): boolean {
    if (value.length !== SHA1_HEX_LENGTH) {
      return false;
    }
    for (let i = 0; i < value.length; i++) {
      const ch: string = value.charAt(i);
      const isDigit: boolean = ch >= '0' && ch <= '9';
      const isLowerHex: boolean = ch >= 'a' && ch <= 'f';
      if (!isDigit && !isLowerHex) {
        return false;
      }
    }
    return true;
  }

  private static isRetryableHttpStatus(status: number): boolean {
    if (status === 408 || status === 425 || status === 429) {
      return true;
    }
    return status >= 500 && status <= 599;
  }

  private static resolveAttemptTotal(expectedSize: number, httpTotalBytes: number): number {
    if (expectedSize >= 0) {
      return expectedSize;
    }
    if (httpTotalBytes > 0) {
      return httpTotalBytes;
    }
    return 0;
  }

  private static emitSnapshot(
    listener: ProgressListener | undefined,
    taskId: string,
    title: string,
    stage: string,
    completedBytes: number,
    totalBytes: number,
    completedItems: number,
    totalItems: number,
    speedBytesPerSec: number,
    finished: boolean,
    failed: boolean,
    errorMessage: string
  ): void {
    if (listener === undefined) {
      return;
    }
    let percent: number = 0;
    if (finished && !failed) {
      percent = 100;
    } else if (totalBytes > 0) {
      percent = Math.min(100, Math.max(0, (completedBytes * 100) / totalBytes));
    }
    const snapshot: ProgressSnapshot = {
      taskId: taskId,
      title: title,
      stage: stage,
      completedBytes: completedBytes,
      totalBytes: totalBytes,
      completedItems: completedItems,
      totalItems: totalItems,
      speedBytesPerSec: speedBytesPerSec,
      percent: percent,
      finished: finished,
      failed: failed,
      errorMessage: errorMessage.length > 0 ? errorMessage : undefined
    };
    try {
      listener(snapshot);
    } catch (error) {
      // Progress listener failures must never abort the download.
    }
  }

  private static errorText<T>(result: CoreResult<T>): string {
    const error = result.error;
    if (error === undefined) {
      return '未知错误';
    }
    if (error.detail !== undefined && error.detail.length > 0) {
      return `${error.message} (${error.detail})`;
    }
    return error.message;
  }

  private static describeError(error: Object): string {
    if (error === undefined || error === null) {
      return '未知错误';
    }
    const be: BusinessError = error as BusinessError;
    const parts: string[] = [];
    if (typeof be.code === 'number') {
      parts.push(`code=${be.code}`);
    }
    if (typeof be.message === 'string' && be.message.length > 0) {
      parts.push(be.message);
    }
    if (parts.length > 0) {
      return parts.join(' ');
    }
    const text: string = String(error);
    return text.length > 0 ? text : '未知错误';
  }
}
