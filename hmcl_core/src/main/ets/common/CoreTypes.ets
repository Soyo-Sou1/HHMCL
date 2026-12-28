/**
 * Core common contracts for HMCL-Harmony (strict ArkTS, no `any`).
 */

export enum LogLevel {
  DEBUG = 'DEBUG',
  INFO = 'INFO',
  WARN = 'WARN',
  ERROR = 'ERROR'
}

export interface LogEntry {
  timestamp: number;
  level: LogLevel;
  tag: string;
  message: string;
}

export interface CoreError {
  code: string;
  message: string;
  detail?: string;
}

export interface CoreResult<T> {
  ok: boolean;
  data?: T;
  error?: CoreError;
}

export class ResultFactory {
  public static success<T>(data: T): CoreResult<T> {
    return { ok: true, data: data };
  }

  public static failure<T>(code: string, message: string, detail?: string): CoreResult<T> {
    return {
      ok: false,
      error: {
        code: code,
        message: message,
        detail: detail
      }
    };
  }
}

export interface CancellationToken {
  isCancelled(): boolean;
  cancel(): void;
}

export class SimpleCancellationToken implements CancellationToken {
  private cancelled: boolean = false;

  public isCancelled(): boolean {
    return this.cancelled;
  }

  public cancel(): void {
    this.cancelled = true;
  }
}

export interface ProgressSnapshot {
  taskId: string;
  title: string;
  stage: string;
  completedBytes: number;
  totalBytes: number;
  completedItems: number;
  totalItems: number;
  speedBytesPerSec: number;
  percent: number;
  finished: boolean;
  failed: boolean;
  errorMessage?: string;
}

export type ProgressListener = (snapshot: ProgressSnapshot) => void;
export type LogListener = (entry: LogEntry) => void;
