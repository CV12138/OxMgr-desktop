import type { BusEvent } from "./types";
import { formatDuration } from "./format";

export type Tone = "ok" | "bad" | "warn" | "info" | "plain";

export interface EventView {
  /** Short label, e.g. "crashed", "job failed". */
  label: string;
  tone: Tone;
  /** One line of facts, e.g. "exit 1 after 3h 12m". */
  detail: string;
  /** Worth an alert in the bell and as a browser notification. */
  alert: boolean;
}

function exitText(code: number | null | undefined, signal: string | null | undefined): string {
  if (signal) return `终止信号 ${signal}`;
  if (code !== undefined && code !== null) return `退出码 ${code}`;
  return "";
}

function join(...parts: (string | false | undefined | null)[]): string {
  return parts.filter(Boolean).join(", ");
}

export function describeEvent(event: BusEvent): EventView {
  const data = event.data ?? {};
  switch (event.event) {
    case "process:started":
      return { label: "正在启动", tone: "info", detail: "", alert: false };
    case "process:online":
      return { label: "已启动", tone: "ok", detail: data.status === "running" ? "" : data.status ?? "", alert: false };
    case "process:stopped":
      return { label: "已停止", tone: "plain", detail: "手动停止", alert: false };
    case "process:exited":
      return {
        label: "已退出",
        tone: "plain",
        detail: join(exitText(data.exit_code, data.signal), data.uptime_secs !== undefined && `运行了 ${formatDuration(data.uptime_secs)}`),
        alert: false,
      };
    case "process:crashed":
      return {
        label: "异常退出",
        tone: "bad",
        detail: join(exitText(data.exit_code, data.signal), data.uptime_secs !== undefined && `运行了 ${formatDuration(data.uptime_secs)}`),
        alert: true,
      };
    case "process:restarting":
      return {
        label: "正在重启",
        tone: "warn",
        detail: join(exitText(data.exit_code, data.signal), `第 ${data.restart_count ?? "?"} 次尝试`, data.delay_secs ? `${data.delay_secs} 秒后` : "立即"),
        alert: false,
      };
    case "process:errored":
      return { label: "已停止重试", tone: "bad", detail: "请手动重启", alert: true };
    case "health:healthy":
      return { label: "正常", tone: "ok", detail: "健康检查通过", alert: false };
    case "health:unhealthy":
      return {
        label: "健康异常",
        tone: "warn",
        detail: join(data.failures !== undefined && `${data.failures} 次检查失败`, data.error),
        alert: true,
      };
    case "job:finished":
      return {
        label: data.success ? "任务完成" : "任务失败",
        tone: data.success ? "ok" : "bad",
        detail: join(
          exitText(data.exit_code, data.signal),
          data.duration_secs !== undefined && `耗时 ${formatDuration(data.duration_secs)}`,
          data.trigger === "manual" && "手动执行",
        ),
        alert: !data.success,
      };
    case "daemon:shutdown":
      return { label: "管理器关闭", tone: "bad", detail: "", alert: false };
    default:
      return { label: event.event, tone: "plain", detail: "", alert: false };
  }
}

/** Stable identity for de-duplicating events from history and the live socket. */
export function eventKey(event: BusEvent): string {
  return `${event.at}:${event.event}:${event.process?.name ?? ""}:${event.data?.exit_code ?? ""}`;
}
