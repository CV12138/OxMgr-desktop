import { useEffect, useRef, useState, type PointerEvent } from "react";
import { stripAnsi } from "../ansi";
import { desktop, errorText } from "../desktop";
import { clockTime, commandLine, readStored, relativeTime, writeStored, formatBytes, formatPercent, statusLabel, stopLabels, stopResults, uptime } from "../format";
import type { Action, BusEvent, ManagedProcess } from "../types";
import type { LiveState } from "../useLive";
import { useModal } from "../useModal";
import { ChevronDownIcon, ChevronUpIcon, CloseIcon, MaximizeIcon, MinimizeIcon } from "./Icons";
import { ProcessHistory } from "./ProcessHistory";
import { ProcessLogs } from "./ProcessLogs";

export type DrawerTab = "logs" | "history" | "details";
const TABS: { id: DrawerTab; label: string }[] = [
  { id: "logs", label: "日志" },
  { id: "history", label: "历史" },
  { id: "details", label: "详情" },
];

const WIDTH_KEY = "oxmgr.drawer.width";
const DEFAULT_WIDTH = 880;
const MIN_WIDTH = 420;

function clampDrawerWidth(width: number): number {
  const max = Math.max(MIN_WIDTH, window.innerWidth - 40);
  return Math.max(MIN_WIDTH, Math.min(width, max));
}

interface Props {
  process: ManagedProcess;
  tab: DrawerTab;
  nowSecs: number;
  busy: boolean;
  followLogs: LiveState["followLogs"];
  liveEvents: BusEvent[];
  onTab: (tab: DrawerTab) => void;
  onAction: (process: ManagedProcess, action: Action) => void;
  onClose: () => void;
}

export function ProcessDrawer({ process, tab, nowSecs, busy, followLogs, liveEvents, onTab, onAction, onClose }: Props) {
  const running = ["running", "restarting", "scheduled"].includes(process.status);
  const job = Boolean(process.schedule);
  const paused = job && process.desired_state === "stopped";
  const drawer = useRef<HTMLElement>(null);
  const dragging = useRef(false);
  const [width, setWidth] = useState(() =>
    clampDrawerWidth(Number(readStored(WIDTH_KEY)) || DEFAULT_WIDTH),
  );
  const [fullscreen, setFullscreen] = useState(false);
  const [statsVisible, setStatsVisible] = useState(true);
  useModal(drawer, onClose, { initialFocus: drawer });

  useEffect(() => () => {
    document.body.style.userSelect = "";
    document.body.style.cursor = "";
  }, []);

  useEffect(() => {
    if (!fullscreen) return;
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopImmediatePropagation();
      setFullscreen(false);
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [fullscreen]);

  const applyWidth = (next: number, persist = false) => {
    const value = clampDrawerWidth(next);
    setWidth(value);
    if (persist) writeStored(WIDTH_KEY, String(value));
  };
  const startResize = (event: PointerEvent<HTMLDivElement>) => {
    event.preventDefault();
    dragging.current = true;
    event.currentTarget.setPointerCapture(event.pointerId);
    document.body.style.userSelect = "none";
    document.body.style.cursor = "col-resize";
  };
  const moveResize = (event: PointerEvent<HTMLDivElement>) => {
    if (dragging.current) applyWidth(window.innerWidth - event.clientX);
  };
  const stopResize = (event: PointerEvent<HTMLDivElement>) => {
    if (!dragging.current) return;
    dragging.current = false;
    if (event.currentTarget.hasPointerCapture(event.pointerId)) {
      event.currentTarget.releasePointerCapture(event.pointerId);
    }
    document.body.style.userSelect = "";
    document.body.style.cursor = "";
    applyWidth(window.innerWidth - event.clientX, true);
  };

  return (
    <div className="overlay" onClick={onClose}>
      <aside
        ref={drawer}
        className={`drawer${fullscreen ? " fullscreen" : ""}`}
        style={{ width: fullscreen ? "100vw" : width }}
        tabIndex={-1}
        role="dialog"
        aria-modal="true"
        aria-label={`服务 ${process.name}`}
        onClick={(event) => event.stopPropagation()}
      >
        <div className="drawer-head">
          <div className="drawer-title">
            <h2>{process.name}</h2>
            <span className={`pill ${process.status}`}>
              <span className="dot" />
              {statusLabel(process.status)}
            </span>
          </div>
          <div className="segmented drawer-tabs" role="tablist" aria-label="服务信息">
            {TABS.map(({ id, label }) => (
              <button
                key={id}
                type="button"
                role="tab"
                id={`tab-${id}`}
                aria-selected={tab === id}
                aria-controls="process-panel"
                onClick={() => onTab(id)}
              >
                {label}
              </button>
            ))}
          </div>
          <div className="drawer-actions">
            <button type="button" className="btn btn-sm" disabled={busy || !process.configured}
              onClick={() => onAction(process, running ? "restart" : "start")}>
              {process.schedule ? (running ? "重排计划" : "启用计划") : running ? "重启" : "启动"}
            </button>
            <button type="button" className="btn btn-sm btn-danger" disabled={busy || !running} onClick={() => onAction(process, "stop")}>
              {process.schedule ? "暂停计划" : "停止"}
            </button>
            <button
              type="button"
              className="icon-btn"
              aria-label={fullscreen ? "退出全屏" : "全屏"}
              title={fullscreen ? "退出全屏 · Esc" : "全屏 · Esc 退出"}
              onClick={() => setFullscreen((value) => !value)}
            >
              {fullscreen ? <MinimizeIcon /> : <MaximizeIcon />}
            </button>
            <button type="button" className="icon-btn" aria-label="关闭" onClick={onClose}>
              <CloseIcon />
            </button>
          </div>
        </div>
        {!fullscreen && (
          <div
            className="drawer-resizer"
            role="separator"
            aria-orientation="vertical"
            aria-label="调整宽度"
            tabIndex={0}
            onPointerDown={startResize}
            onPointerMove={moveResize}
            onPointerUp={stopResize}
            onPointerCancel={stopResize}
            onKeyDown={(event) => {
              if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
              event.preventDefault();
              applyWidth(width + (event.key === "ArrowLeft" ? 24 : -24), true);
            }}
          />
        )}

        <button
          type="button"
          className="stats-toggle"
          aria-label={statsVisible ? "隐藏概览" : "显示概览"}
          title={statsVisible ? "隐藏概览" : "显示概览"}
          onClick={() => setStatsVisible((value) => !value)}
        >
          {statsVisible ? <ChevronUpIcon /> : <ChevronDownIcon />}
        </button>

        <div className="drawer-body">
          {statsVisible && (
            <div className="stats">
              <Stat label="CPU" value={formatPercent(process.cpu_percent)} />
              <Stat label="内存" value={formatBytes(process.memory_bytes)} />
              {job ? (
                <Stat
                  label="下次执行"
                  value={paused ? "暂停" : process.next_run_at ? relativeTime(process.next_run_at, nowSecs) : "-"}
                />
              ) : (
                <Stat label="运行时长" value={uptime(process, nowSecs)} />
              )}
              <Stat label="PID" value={String(process.pid ?? "-")} />
              <Stat label="重启次数" value={process.id < 0 ? "-" : String(process.restart_count)} />
            </div>
          )}

          <div id="process-panel" role="tabpanel" aria-labelledby={`tab-${tab}`} className="tab-panel">
            {tab === "logs" ? (
              process.id < 0
                ? <div className="card empty">服务尚未启动。启动后可在这里查看日志。</div>
                : <ProcessLogs process={process} followLogs={followLogs} />
            ) : tab === "history" ? (
              <ProcessHistory process={process} nowSecs={nowSecs} liveEvents={liveEvents} />
            ) : (
              <Details process={process} />
            )}
          </div>
        </div>
      </aside>
    </div>
  );
}

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <div className="card stat">
      <div className="label">{label}</div>
      <div className="value">{value}</div>
    </div>
  );
}

function Details({ process }: { process: ManagedProcess }) {
  const [locationError, setLocationError] = useState("");
  const openLocation = async (kind: "logs" | "service") => {
    setLocationError("");
    try { await desktop.openLocation(kind, process.name); }
    catch (err) { setLocationError(errorText(err)); }
  };
  const stopCode = process.last_stop_code;
  const rows: [string, string][] = [
    ["ID", process.id < 0 ? "尚未启动" : String(process.id)],
    ["命名空间", process.namespace ?? "-"],
    ["启动命令", commandLine(process)],
    ["工作目录", process.cwd || "-"],
    ["目标状态", statusLabel(process.desired_state)],
    ["健康检查", { healthy: "正常", unhealthy: "异常", unknown: "未检测" }[process.health_status] + (process.last_health_error ? ` · ${process.last_health_error}` : "")],
    ...(process.health_check ? [
      ["最近检测（本地）", process.last_health_check ? clockTime(process.last_health_check) : "-"],
      ["连续失败", String(process.health_failures ?? 0) + " / " + process.health_check.max_failures],
      ["检查间隔 / 超时", process.health_check.interval_secs + " 秒 / " + process.health_check.timeout_secs + " 秒"],
      ["已重启 / 上限", process.restart_count + " / " + process.max_restarts],
    ] as [string, string][] : []),
    ...(process.stop_method ? [
      ["停机方式", stopLabels[process.stop_method]],
      ["允许强制结束", process.allow_force_kill ? "是" : "否"],
    ] as [string, string][] : []),
    ...(process.last_stop_method ? [
      ["上次停机结果", stopResults[process.last_stop_method] +
        (stopCode != null && stopCode !== process.last_exit_code ? " · 退出码 " + stopCode : "")],
    ] as [string, string][] : []),
    ["上次退出码", process.last_exit_code === null ? "-" : String(process.last_exit_code)],
    ["启动时间", process.last_started_at ? clockTime(process.last_started_at) : "-"],
    ["停止时间", process.last_stopped_at ? clockTime(process.last_stopped_at) : "-"],
    ["运行模式", process.cluster_mode ? `集群 × ${process.cluster_instances ?? "auto"}` : "单实例"],
    ["文件监控", process.watch ? "开启" : "关闭"],
    ["定时重启（UTC）", process.cron_restart ?? "-"],
    ["下次重启（本地）", process.next_cron_restart ? clockTime(process.next_cron_restart) : "-"],
    ...(process.schedule ? ([["执行计划", process.schedule]] as [string, string][]) : []),
    ["标准输出", process.stdout_log || "-"],
    ["错误输出", process.stderr_log || "-"],
  ];
  return (
    <>
      {process.last_error && (
        <div className="error-box">
          <code>{stripAnsi(process.last_error)}</code>
        </div>
      )}
      {desktop.management && <div className="config-actions">
        <button type="button" className="btn btn-sm" disabled={!process.configured}
          title="打开已保存的工作目录，留空时打开管理器目录" onClick={() => void openLocation("service")}>打开工作目录</button>
        <button type="button" className="btn btn-sm" title="打开管理器的 state/logs" onClick={() => void openLocation("logs")}>打开日志目录</button>
      </div>}
      {locationError && <div className="error-box" role="alert">{locationError}</div>}
      <dl className="kv">
        {rows.map(([key, value]) => (
          <div key={key} style={{ display: "contents" }}>
            <dt>{key}</dt>
            <dd>{value}</dd>
          </div>
        ))}
      </dl>
    </>
  );
}
