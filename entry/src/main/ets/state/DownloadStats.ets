import { DownloadTaskState } from './LauncherStore';

/**
 * Pure helpers shared by the download center entry badge and the task sheet.
 */
export function countActiveDownloads(tasks: DownloadTaskState[]): number {
  let count: number = 0;
  for (const task of tasks) {
    if (!task.finished) {
      count += 1;
    }
  }
  return count;
}

export function countFinishedDownloads(tasks: DownloadTaskState[]): number {
  let count: number = 0;
  for (const task of tasks) {
    if (task.finished) {
      count += 1;
    }
  }
  return count;
}

export function countFailedDownloads(tasks: DownloadTaskState[]): number {
  let count: number = 0;
  for (const task of tasks) {
    if (task.failed) {
      count += 1;
    }
  }
  return count;
}

/** Aggregated percent of every unfinished task (0..100). */
export function overallDownloadPercent(tasks: DownloadTaskState[]): number {
  let completed: number = 0;
  let total: number = 0;
  let percentSum: number = 0;
  let active: number = 0;
  for (const task of tasks) {
    if (!task.finished) {
      active += 1;
      completed += task.completedBytes;
      total += task.totalBytes > 0 ? task.totalBytes : task.completedBytes;
      percentSum += Math.max(0, Math.min(100, task.percent));
    }
  }
  if (active === 0) {
    return tasks.length > 0 ? 100 : 0;
  }
  if (total <= 0) {
    return Math.floor(percentSum / active);
  }
  return Math.max(0, Math.min(100, Math.floor((completed * 100) / total)));
}

export function totalDownloadSpeed(tasks: DownloadTaskState[]): number {
  let speed: number = 0;
  for (const task of tasks) {
    if (!task.finished) {
      speed += task.speedBytesPerSec;
    }
  }
  return speed;
}

export function formatSpeed(bytesPerSecond: number): string {
  if (bytesPerSecond >= 1024 * 1024) {
    return (bytesPerSecond / (1024 * 1024)).toFixed(2) + ' MB/s';
  }
  return Math.max(0, Math.round(bytesPerSecond / 1024)).toString() + ' KB/s';
}

export function formatBytes(bytes: number): string {
  if (bytes >= 1024 * 1024 * 1024) {
    return (bytes / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }
  if (bytes >= 1024 * 1024) {
    return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
  }
  return Math.max(0, Math.round(bytes / 1024)).toString() + ' KB';
}

export function downloadStageLabel(task: DownloadTaskState): string {
  if (task.failed) {
    return '失败';
  }
  if (task.finished) {
    return '已完成';
  }
  if (task.stage === 'retrying') {
    return '重试中';
  }
  if (task.stage === 'verifying') {
    return '校验中';
  }
  if (task.stage === 'cancelling') {
    return '正在取消';
  }
  if (task.stage === 'starting') {
    return '准备中';
  }
  return '下载中';
}
