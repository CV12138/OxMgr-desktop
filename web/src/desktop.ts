import type { ManagedProcess, StopMethod } from "./types";

export interface ServiceConfig {
  pending?: boolean;
  namespace?: string;
  start_order?: number | null;
  stop_timeout_secs?: number | null;
  stop_method?: StopMethod;
  allow_force_kill?: boolean;
  desktop_stop_command?: string;
  desktop_port?: number | null;
  schedule?: string | null;
  cron_restart?: string | null;
  health_cmd?: string | null;
  health_interval_secs?: number | null;
  health_timeout_secs?: number | null;
  health_max_failures?: number | null;
  max_restarts?: number | null;
  name: string;
  program: string;
  args: string;
  cwd: string;
  env: Record<string, string>;
  restart_policy: "never" | "always" | "on_failure";
}

export function stopMethod(app?: ServiceConfig): StopMethod {
  return app?.stop_method ?? (app?.desktop_stop_command?.trim() ? "custom" : "generic");
}

export interface ConfigSnapshot {
  revision: string;
  apps: ServiceConfig[];
  message: string;
}

type Reply = { id: number; ok: boolean; data?: unknown; error?: string };
interface WebView {
  supportsManagement?: boolean;
  supportsUpdates?: boolean;
  postMessage(message: { id: number; method: string; payload: object }): void;
  addEventListener(type: "message", handler: (event: MessageEvent<Reply>) => void): void;
}

const browser = window as Window & { oxDesktop?: WebView; chrome?: { webview?: WebView } };
const host = browser.oxDesktop ?? browser.chrome?.webview;
const pending = new Map<number, (reply: Reply) => void>();
let nextId = 1;

host?.addEventListener("message", ({ data }) => pending.get(data.id)?.(data));

function call<T>(method: string, payload: object = {}): Promise<T> {
  return new Promise((resolve, reject) => {
    if (!host) return reject(new Error("请使用 OxMgr 桌面程序打开服务面板。"));
    const id = nextId++;
    const timer = window.setTimeout(() => {
      pending.delete(id);
      reject(new Error("桌面程序响应超时，请刷新配置并核对服务状态。"));
    }, 180000);
    pending.set(id, (result) => {
      window.clearTimeout(timer);
      pending.delete(id);
      if (result.ok) resolve(result.data as T);
      else reject(new Error(result.error || "操作失败，请检查管理器日志。"));
    });
    try {
      host.postMessage({ id, method, payload });
    } catch (error) {
      window.clearTimeout(timer);
      pending.delete(id);
      reject(error);
    }
  });
}

export const desktop = {
  management: host?.supportsManagement === true,
  windowReady: () => call("windowReady"),
  exportLogs: (text: string) => call<boolean>("exportLogs", { text }),
  clearLogs: ({ name, id, pid, last_started_at }: ManagedProcess) =>
    call<{ count: number }>("clearLogs", { expected: { name, id, pid, started: last_started_at } }),
  openLocation: (kind: "config" | "service" | "logs", name?: string) =>
    call<boolean>("openLocation", { kind, name }),
  exitState: () => call<{ all: string[]; owned: string[]; force: string[]; generic: boolean }>("exitState"),
  closeWindow: () => call("closeWindow"),
  exit: (scope: "all" | "owned") => call("exit", { scope }),
  remove: (revision: string, name: string) => call<ConfigSnapshot>("remove", { revision, name }),
  forget: (revision: string, name: string, id: number) => call<ConfigSnapshot>("forget", { revision, name, id }),
  supportsUpdates: !!host && host.supportsUpdates !== false,
  checkUpdates: (manual: boolean) =>
    call<{ status: "available" | "current" | "unavailable" | "skipped"; version?: string }>(
      manual ? "checkUpdatesNow" : "checkUpdates",
    ),
  openRelease: () => call<boolean>("openRelease"),
  load: () => call<ConfigSnapshot>("load"),
  save: (revision: string, original: string, app: ServiceConfig) =>
    call<ConfigSnapshot>("save", { revision, original, app }),
  action: (revision: string, process: ManagedProcess, action: "start" | "stop" | "restart") => {
    const { name, id, pid, last_started_at: started } = process;
    const expected = host?.supportsManagement && action !== "start" ? { name, id, pid, started } : undefined;
    return call<{ message: string }>("action", {
      revision, name, action, expected,
    });
  },
  pick: (kind: "program" | "directory") => call<string>(kind),
};

export function errorText(error: unknown) {
  return error instanceof Error ? error.message : String(error);
}

export function mergedServices(live: ManagedProcess[], apps: ServiceConfig[]): ManagedProcess[] {
  const names = new Set(live.map((p) => p.name));
  const configured = new Map(apps.map((app) => [app.name, app]));
  const items: ManagedProcess[] = live.map((p) => {
    const entry = configured.get(p.name);
    const namespace = entry?.namespace === undefined ? p.namespace : entry.namespace || null;
    if (entry && p.status === "stopped") {
      return { ...p, namespace, configured: true, command: entry.program, args: entry.args ? [entry.args] : [], cwd: entry.cwd };
    }
    return { ...p, namespace, configured: !!entry, pending: !!entry?.pending && ["running", "scheduled", "restarting"].includes(p.status) };
  });
  for (const [index, app] of apps.entries()) {
    if (names.has(app.name)) continue;
    items.push({
      id: -(index + 1), name: app.name, command: app.program, args: app.args ? [app.args] : [],
      configured: true, cwd: app.cwd, pid: null, namespace: app.namespace || null, status: "stopped", desired_state: "stopped",
      cpu_percent: 0, memory_bytes: 0, restart_count: 0, max_restarts: 0, last_exit_code: null,
      stdout_log: "", stderr_log: "", health_status: "unknown", last_health_error: null, last_error: null,
      last_started_at: null, last_stopped_at: null, cluster_mode: false, cluster_instances: null,
      watch: false, cron_restart: null,
    });
  }
  if (desktop.management) {
    for (const item of items) {
      const app = configured.get(item.name);
      if (app && !item.pid && !["scheduled", "restarting"].includes(item.status)) {
        item.stop_method = stopMethod(app);
        item.allow_force_kill = app.allow_force_kill ?? false;
        item.schedule = app.schedule;
        item.cron_restart = app.cron_restart ?? null;
      }
    }
    const order = new Map(apps.map((app, index) => [app.name, app.start_order ?? index]));
    items.sort((a, b) => (order.get(a.name) ?? Infinity) - (order.get(b.name) ?? Infinity));
  }
  return items;
}
