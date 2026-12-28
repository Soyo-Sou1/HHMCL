import { hilog } from '@kit.PerformanceAnalysisKit';
import { LogEntry, LogLevel, LogListener } from './CoreTypes';

const HMCL_LOG_DOMAIN: number = 0x3200;
const DEFAULT_CAPACITY: number = 1000;
const DEFAULT_TAG: string = 'HMCL';

/**
 * Launcher-wide log centre.
 *
 * - Mirror every entry to HarmonyOS hilog (best effort).
 * - Keep the most recent 1000 entries in an in-memory ring buffer.
 * - Allow the UI to subscribe to live log entries and export plain text logs.
 *
 * The class is intentionally free of ArkUI dependencies so it can be used by
 * hmcl_core and tested independently.
 */
export class HmclLogger {
  private static instance: HmclLogger | undefined = undefined;

  private readonly capacity: number;
  private entries: LogEntry[] = [];
  private head: number = 0;
  private readonly listeners: Map<number, LogListener> = new Map<number, LogListener>();
  private nextListenerId: number = 1;

  private constructor(capacity: number = DEFAULT_CAPACITY) {
    if (capacity < 1) {
      this.capacity = DEFAULT_CAPACITY;
    } else {
      this.capacity = capacity;
    }
  }

  public static getInstance(): HmclLogger {
    let instance: HmclLogger | undefined = HmclLogger.instance;
    if (instance === undefined) {
      instance = new HmclLogger(DEFAULT_CAPACITY);
      HmclLogger.instance = instance;
    }
    return instance;
  }

  public debug(tag: string, message: string): void {
    this.log(LogLevel.DEBUG, tag, message);
  }

  public info(tag: string, message: string): void {
    this.log(LogLevel.INFO, tag, message);
  }

  public warn(tag: string, message: string): void {
    this.log(LogLevel.WARN, tag, message);
  }

  public error(tag: string, message: string): void {
    this.log(LogLevel.ERROR, tag, message);
  }

  /**
   * Append one log entry. Never throws, even when hilog or a listener fails.
   */
  public log(level: LogLevel, tag: string, message: string): void {
    const safeTag: string = tag.length > 0 ? tag : DEFAULT_TAG;
    const safeMessage: string = message.length > 0 ? message : '';
    const entry: LogEntry = {
      timestamp: Date.now(),
      level: level,
      tag: safeTag,
      message: safeMessage
    };

    this.appendToRing(entry);
    this.writeToHilog(entry);
    this.notifyListeners(entry);
  }

  /**
   * Returns chronological copies of buffered entries at or above minLevel.
   */
  public getLogs(minLevel: LogLevel = LogLevel.DEBUG): LogEntry[] {
    const ordered: LogEntry[] = this.collectOrderedEntries();
    const result: LogEntry[] = [];
    const minRank: number = HmclLogger.levelRank(minLevel);
    for (const entry of ordered) {
      if (HmclLogger.levelRank(entry.level) >= minRank) {
        result.push(HmclLogger.cloneEntry(entry));
      }
    }
    return result;
  }

  /**
   * Returns the newest `limit` entries (chronological order) filtered by level.
   */
  public getRecentLogs(limit: number = 200, minLevel: LogLevel = LogLevel.DEBUG): LogEntry[] {
    const filtered: LogEntry[] = this.getLogs(minLevel);
    if (limit <= 0) {
      return [];
    }
    if (filtered.length <= limit) {
      return filtered;
    }
    return filtered.slice(filtered.length - limit);
  }

  /**
   * Filter entries by level, exact tag and case-insensitive keyword in message/tag.
   */
  public queryLogs(
    minLevel: LogLevel = LogLevel.DEBUG,
    tag: string = '',
    keyword: string = ''
  ): LogEntry[] {
    const filteredByLevel: LogEntry[] = this.getLogs(minLevel);
    if (tag.length === 0 && keyword.length === 0) {
      return filteredByLevel;
    }
    const lowerKeyword: string = keyword.toLowerCase();
    const result: LogEntry[] = [];
    for (const entry of filteredByLevel) {
      if (tag.length > 0 && entry.tag !== tag) {
        continue;
      }
      if (lowerKeyword.length > 0) {
        const haystack: string = (entry.tag + ' ' + entry.message).toLowerCase();
        if (haystack.indexOf(lowerKeyword) < 0) {
          continue;
        }
      }
      result.push(entry);
    }
    return result;
  }

  /**
   * Export buffered logs as plain text, one entry per line.
   */
  public exportText(minLevel: LogLevel = LogLevel.DEBUG): string {
    const logs: LogEntry[] = this.getLogs(minLevel);
    const lines: string[] = [];
    for (const entry of logs) {
      lines.push(this.formatLine(entry));
    }
    return lines.join('\n');
  }

  /**
   * Subscribe to live entries. Returns a subscription id for unsubscribe().
   */
  public subscribe(listener: LogListener): number {
    const id: number = this.nextListenerId;
    this.nextListenerId = this.nextListenerId + 1;
    this.listeners.set(id, listener);
    return id;
  }

  /**
   * Remove one subscription. Returns true when an entry was removed.
   */
  public unsubscribe(listenerId: number): boolean {
    return this.listeners.delete(listenerId);
  }

  public clearListeners(): void {
    this.listeners.clear();
  }

  /**
   * Clear buffered entries but keep active subscriptions intact.
   */
  public clear(): void {
    this.entries = [];
    this.head = 0;
  }

  public getEntryCount(): number {
    return this.entries.length;
  }

  public getCapacity(): number {
    return this.capacity;
  }

  private appendToRing(entry: LogEntry): void {
    if (this.entries.length < this.capacity) {
      this.entries.push(entry);
      return;
    }
    this.entries[this.head] = entry;
    this.head = (this.head + 1) % this.capacity;
  }

  private collectOrderedEntries(): LogEntry[] {
    const ordered: LogEntry[] = [];
    const count: number = this.entries.length;
    if (count < this.capacity || this.head === 0) {
      for (let i = 0; i < count; i++) {
        ordered.push(this.entries[i]);
      }
      return ordered;
    }
    for (let i = 0; i < count; i++) {
      const index: number = (this.head + i) % count;
      ordered.push(this.entries[index]);
    }
    return ordered;
  }

  private writeToHilog(entry: LogEntry): void {
    try {
      if (entry.level === LogLevel.DEBUG) {
        hilog.debug(HMCL_LOG_DOMAIN, entry.tag, '%{public}s', entry.message);
      } else if (entry.level === LogLevel.INFO) {
        hilog.info(HMCL_LOG_DOMAIN, entry.tag, '%{public}s', entry.message);
      } else if (entry.level === LogLevel.WARN) {
        hilog.warn(HMCL_LOG_DOMAIN, entry.tag, '%{public}s', entry.message);
      } else {
        hilog.error(HMCL_LOG_DOMAIN, entry.tag, '%{public}s', entry.message);
      }
    } catch (error) {
      // hilog is unavailable in some preview/test environments; the in-memory
      // ring buffer remains authoritative and must keep working.
    }
  }

  private notifyListeners(entry: LogEntry): void {
    if (this.listeners.size === 0) {
      return;
    }
    const snapshot: LogListener[] = [];
    this.listeners.forEach((listener: LogListener) => {
      snapshot.push(listener);
    });
    for (const listener of snapshot) {
      try {
        listener(HmclLogger.cloneEntry(entry));
      } catch (error) {
        // A broken UI subscriber must never break logging for the rest of the app.
      }
    }
  }

  private formatLine(entry: LogEntry): string {
    const safeMessage: string = entry.message.split('\r\n').join('\\n').split('\n').join('\\n');
    return `[${this.formatTimestamp(entry.timestamp)}] [${entry.level}] [${entry.tag}] ${safeMessage}`;
  }

  private formatTimestamp(timestamp: number): string {
    const date: Date = new Date(timestamp);
    const year: string = HmclLogger.padNumber(date.getFullYear(), 4);
    const month: string = HmclLogger.padNumber(date.getMonth() + 1, 2);
    const day: string = HmclLogger.padNumber(date.getDate(), 2);
    const hour: string = HmclLogger.padNumber(date.getHours(), 2);
    const minute: string = HmclLogger.padNumber(date.getMinutes(), 2);
    const second: string = HmclLogger.padNumber(date.getSeconds(), 2);
    const millis: string = HmclLogger.padNumber(date.getMilliseconds(), 3);
    return `${year}-${month}-${day} ${hour}:${minute}:${second}.${millis}`;
  }

  private static padNumber(value: number, width: number): string {
    let text: string = Math.floor(Math.abs(value)).toString();
    while (text.length < width) {
      text = '0' + text;
    }
    return text;
  }

  private static levelRank(level: LogLevel): number {
    if (level === LogLevel.DEBUG) {
      return 0;
    }
    if (level === LogLevel.INFO) {
      return 1;
    }
    if (level === LogLevel.WARN) {
      return 2;
    }
    if (level === LogLevel.ERROR) {
      return 3;
    }
    return 0;
  }

  private static cloneEntry(entry: LogEntry): LogEntry {
    const copy: LogEntry = {
      timestamp: entry.timestamp,
      level: entry.level,
      tag: entry.tag,
      message: entry.message
    };
    return copy;
  }
}

/**
 * Shared launcher logger singleton for modules that prefer a direct import.
 */
export const hmclLogger: HmclLogger = HmclLogger.getInstance();
