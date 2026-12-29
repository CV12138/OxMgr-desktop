import type { ManagedProcess, ProcessStatus } from "./types";

export const stopLabels = { generic: "通用停机", redis: "Redis 原生停机", custom: "自定义停止命令" };
export const stopResults = { normal: "正常停机", forced: "强制结束", interrupted: "控制台中断退出，未确认正常收尾" };
export const interruptWarning = "未处理 Ctrl+C 的程序可能直接退出。数据库请优先选原生或自定义停机。";
export const forceWarning = "正常停机失败或超时后可能强制结束进程，导致数据丢失。";

export const LIVE_STATUSES: ProcessStatus[] = ["running", "restarting"];
export const ISSUE_STATUSES: ProcessStatus[] = ["crashed", "errored"];

export function formatDuration(totalSecs: number): string {
  const secs = Math.max(0, Math.floor(totalSecs));
  const days = Math.floor(secs / 86400);
  const hours = Math.floor((secs % 86400) / 3600);
  const minutes = Math.floor((secs % 3600) / 60);
  if (days > 0) return `${days}d ${hours}h`;
  if (hours > 0) return `${hours}h ${minutes}m`;
  if (minutes > 0) return `${minutes}m`;
  return `${secs}s`;
}

export function uptime(process: ManagedProcess, nowSecs: number): string {
  if (!LIVE_STATUSES.includes(process.status) || !process.last_started_at) return "-";
  return formatDuration(nowSecs - process.last_started_at);
}

export function formatBytes(bytes: number): string {
  if (!bytes || bytes < 0) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let exp = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
  const digits = (value: number) => (value >= 100 || exp === 0 ? 0 : 1);
  let value = bytes / 1024 ** exp;
  // 1023.96 KB must read "1.0 MB", not "1024.0 KB".
  if (Number(value.toFixed(digits(value))) >= 1024 && exp < units.length - 1) {
    exp += 1;
    value = bytes / 1024 ** exp;
  }
  return `${value.toFixed(digits(value))} ${units[exp]}`;
}

export function formatPercent(value: number): string {
  return `${(Number.isFinite(value) ? value : 0).toFixed(1)} %`;
}

export function clockTime(epochSecs: number): string {
  return new Date(epochSecs * 1000).toLocaleTimeString([], { hour12: false });
}

export function commandLine(process: ManagedProcess): string {
  return [process.command, ...process.args].join(" ");
}

export function statusLabel(status: ProcessStatus): string {
  return { running: "运行中", stopped: "已停止", crashed: "已崩溃", errored: "异常停止", restarting: "重启中", scheduled: "已计划" }[status] ?? status;
}

/** Log files prefix every line with `YYYY-MM-DD HH:MM:SS: `. */
const LOG_PREFIX = /^\d{4}-\d{2}-\d{2} (\d{2}:\d{2}:\d{2}): ?(.*)$/;

export function parseLogLine(line: string): { time: string; text: string; stamp?: string } {
  const match = LOG_PREFIX.exec(line);
  return match ? { time: match[1] ?? "", text: match[2] ?? "", stamp: line.slice(0, 19) } : { time: "", text: line };
}

/** Points for a 0..1 sparkline polyline inside a width × height box. */
export function sparkline(values: number[], width: number, height: number): string {
  if (values.length < 2) return "";
  const max = Math.max(...values, 1e-9);
  return values
    .map((value, index) => {
      const x = (index * width) / (values.length - 1);
      const y = height - 2 - (value / max) * (height - 4);
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(" ");
}

let lineKey = 0;

/** Unique React key for log lines, shared by file tails and live lines. */
export function nextLineKey(): number {
  lineKey += 1;
  return lineKey;
}

/** localStorage read that survives private windows and blocked storage. */
export function readStored(key: string): string | null {
  try {
    return localStorage.getItem(key);
  } catch {
    return null;
  }
}

export function writeStored(key: string, value: string): void {
  try {
    localStorage.setItem(key, value);
  } catch {
    // Storage unavailable: the choice is just not remembered.
  }
}

/** "3h 12m ago" / "in 3h 12m" relative to `nowSecs`. */
export function relativeTime(epochSecs: number, nowSecs: number): string {
  const diff = epochSecs - nowSecs;
  if (Math.abs(diff) < 5) return "刚刚";
  const text = formatDuration(Math.abs(diff));
  return diff > 0 ? `${text} 后` : `${text} 前`;
}

/** Short absolute date and time, e.g. "30 Nov, 18:24". */
export function shortDateTime(epochSecs: number): string {
  return new Date(epochSecs * 1000).toLocaleString([], {
    day: "numeric",
    month: "short",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  });
}

export function isJob(process: ManagedProcess): boolean {
  return Boolean(process.schedule);
}
