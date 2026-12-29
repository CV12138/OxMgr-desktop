import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { desktop, errorText, mergedServices, type ConfigSnapshot } from "../desktop";
import { ServiceEditor } from "./ServiceEditor";
import { WindowExit } from "./WindowExit";
import { BatchDialog } from "./BatchDialog";
import { useUpdates } from "./Updates";
import { api } from "../api";
import { clockTime, formatBytes, formatPercent, forceWarning, interruptWarning, ISSUE_STATUSES, sparkline, stopLabels } from "../format";
import type { Action, BusEvent, ManagedProcess, Session } from "../types";
import { useLive } from "../useLive";
import { describeEvent, eventKey } from "../events";
import { isModalOpen, useModal } from "../useModal";
import { EnvLabel } from "./EnvLabel";
import { CloseIcon, LogoutIcon, Logo, RestartIcon, SearchIcon, Sparkline } from "./Icons";
import { Alerts } from "./Alerts";
import { ProcessDrawer, type DrawerTab } from "./ProcessDrawer";
import { ProcessTable, type ProcessGroup } from "./ProcessTable";

type Filter = "all" | "running" | "issues" | "stopped";
type Confirm = { title: string; body: string; label: string; danger: boolean; run: () => Promise<void> };
type Toast = { id: number; text: string; bad: boolean };

// The predicate is called `accepts`, not `match`: a `.match(...)` call reads
// like String.prototype.match to static analysis (CodeQL js/regex-injection).
const FILTERS: { id: Filter; label: string; accepts: (p: ManagedProcess) => boolean }[] = [
  { id: "all", label: "全部", accepts: () => true },
  { id: "running", label: "运行中", accepts: (p) => p.status === "running" },
  { id: "issues", label: "异常", accepts: hasIssue },
  { id: "stopped", label: "已停止", accepts: (p) => p.status === "stopped" },
];

function hasIssue(p: ManagedProcess): boolean {
  return ISSUE_STATUSES.includes(p.status) || lastRunFailed(p) || p.health_status === "unhealthy" || (p.status === "running" && !!p.last_error);
}

function lastRunFailed(process: ManagedProcess): boolean {
  const last = process.job_runs?.at(-1);
  return Boolean(process.schedule && last && !last.success);
}

export function Dashboard({ session, onSignedOut }: { session: Session; onSignedOut: () => void }) {
  const live = useLive(onSignedOut);
  const { refreshProcesses } = live;
  const updates = useUpdates();
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState<Filter>("all");
  const [grouped, setGrouped] = useState(false);
  const [config, setConfig] = useState<ConfigSnapshot | null>(null);
  const [loading, setLoading] = useState(false);
  const [loadError, setLoadError] = useState("");
  const [editing, setEditing] = useState<string | null>(null);
  const [batch, setBatch] = useState<{ items: ManagedProcess[]; revision: string } | null>(null);
  const [batchRunning, setBatchRunning] = useState(false);
  const [open, setOpen] = useState<{ name: string; tab: DrawerTab } | null>(null);
  const [savedEvents, setSavedEvents] = useState<BusEvent[]>([]);
  const [confirm, setConfirm] = useState<Confirm | null>(null);
  const [toasts, setToasts] = useState<Toast[]>([]);
  const [busy, setBusy] = useState<Set<string>>(new Set());
  const [nowSecs, setNowSecs] = useState(() => Date.now() / 1000);
  const searchRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    const timer = window.setInterval(() => setNowSecs(Date.now() / 1000), 1000);
    const onKey = (event: KeyboardEvent) => {
      const target = event.target as HTMLElement | null;
      const typing =
        target instanceof HTMLInputElement ||
        target instanceof HTMLTextAreaElement ||
        target instanceof HTMLSelectElement ||
        Boolean(target?.isContentEditable);
      if (event.key === "/" && !typing && !isModalOpen()) {
        event.preventDefault();
        searchRef.current?.focus();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => {
      window.clearInterval(timer);
      window.removeEventListener("keydown", onKey);
    };
  }, []);

  const toast = useCallback((text: string, bad = false) => {
    const id = Date.now() + Math.random();
    setToasts((prev) => [...prev, { id, text, bad }]);
    if (!bad) window.setTimeout(() => setToasts((prev) => prev.filter((t) => t.id !== id)), 4000);
  }, []);

  const reloadConfig = useCallback(async (notify = true) => {
    setLoading(true);
    try {
      const loaded = await desktop.load();
      if (desktop.management) await refreshProcesses().catch(() => {});
      setConfig(loaded);
      setLoadError("");
      if (notify) toast("已重新读取 oxfile.toml，共 " + loaded.apps.length + " 个服务。");
    } catch (err) {
      setConfig(null);
      setLoadError(errorText(err));
    } finally {
      setLoading(false);
    }
  }, [toast, refreshProcesses]);

  useEffect(() => { void reloadConfig(false); }, [reloadConfig]);

  const runAction = useCallback(
    async (process: ManagedProcess, action: Action) => {
      const target = process.name;
      setBusy((prev) => new Set(prev).add(target));
      try {
        const result = await desktop.action(config?.revision ?? "", process, action);
        toast(result.message);
        if (desktop.management) await reloadConfig(false);
      } catch (err) {
        toast(err instanceof Error ? err.message : String(err), true);
      } finally {
        setBusy((prev) => {
          const next = new Set(prev);
          next.delete(target);
          return next;
        });
      }
    },
    [toast, config, reloadConfig],
  );

  // Saved history, so recent events and alerts survive a page reload.
  useEffect(() => {
    let cancelled = false;
    api
      .history(undefined, 100)
      .then((events) => !cancelled && setSavedEvents(events))
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, []);

  const allEvents = useMemo(() => {
    const seen = new Set<string>();
    const merged: BusEvent[] = [];
    for (const event of [...live.events, ...savedEvents]) {
      const key = eventKey(event);
      if (seen.has(key)) continue;
      seen.add(key);
      merged.push(event);
    }
    return merged.sort((a, b) => b.at - a.at);
  }, [live.events, savedEvents]);

  const openHistory = useCallback((name: string) => {
    if (live.processes?.some((p) => p.name === name) || config?.apps.some((app) => app.name === name))
      setOpen({ name, tab: "history" });
    else toast("此服务已从当前列表移除。");
  }, [live.processes, config, toast]);

  const onAction = useCallback(
    (process: ManagedProcess, action: Action) => {
      if (action === "start") {
        void runAction(process, action);
        return;
      }
      const verb = process.schedule
        ? (action === "stop" ? "暂停计划" : "重排计划")
        : action === "stop" ? "停止" : "重启";
      const method = process.stop_method;
      const warnings = [];
      if (desktop.management) {
        if (process.pid) {
          if (method) warnings.push("将按启动时的配置执行" + stopLabels[method] + "。");
          if (method === "generic") warnings.push(interruptWarning);
          if (method === "custom") warnings.push("请核对命令指向本实例。");
          if (process.allow_force_kill) warnings.push(forceWarning);
        } else {
          warnings.push(process.schedule ? "将取消当前排期。" : "将取消等待中的重启。");
        }
      } else {
        warnings.push("现有连接会中断，部分程序可能被强制结束。请先保存数据。");
      }
      if (action === "restart") warnings.push(verb + "时将应用已保存的配置。");
      setConfirm({
        title: verb + " " + process.name + "？",
        body: warnings.join(""),
        label: verb,
        danger: action === "stop" || !!(process.pid && process.allow_force_kill),
        run: () => runAction(process, action),
      });
    },
    [runAction],
  );

  const processes = useMemo(() => mergedServices(live.processes ?? [], config?.apps ?? []), [live.processes, config]);
  const counts = useMemo(() => {
    const result: Record<Filter, number> = { all: 0, running: 0, issues: 0, stopped: 0 };
    for (const process of processes) {
      for (const f of FILTERS) if (f.accepts(process)) result[f.id] += 1;
    }
    return result;
  }, [processes]);

  const groups = useMemo<ProcessGroup[]>(() => {
    const needle = query.trim().toLowerCase();
    const accepts = FILTERS.find((f) => f.id === filter)!.accepts;
    const visible = processes
      .filter((p) => accepts(p))
      .filter(
        (p) =>
          !needle ||
          [p.name, p.namespace ?? "", p.command, String(p.pid ?? ""), String(p.id)].some((v) =>
            v.toLowerCase().includes(needle),
          ),
      )
      .sort((a, b) => desktop.management ? 0 : Number(ISSUE_STATUSES.includes(b.status)) - Number(ISSUE_STATUSES.includes(a.status)));
    if (!grouped) return [{ name: "all", processes: visible }];
    const byNamespace = new Map<string, ManagedProcess[]>();
    for (const process of visible) {
      const key = process.namespace ?? "默认";
      byNamespace.set(key, [...(byNamespace.get(key) ?? []), process]);
    }
    return [...byNamespace.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([name, list]) => ({ name, processes: list }));
  }, [processes, query, filter, grouped]);

  const hasNamespaces = processes.some((p) => p.namespace);
  const issues = processes.filter(hasIssue);
  const services = processes.filter((p) => !p.schedule);
  const runningServices = services.filter((p) => p.status === "running").length;
  const totalCpu = live.cpuHistory.at(-1) ?? 0;
  const totalMem = live.memHistory.at(-1) ?? 0;
  const openProcess = open ? processes.find((p) => p.name === open.name) : undefined;

  const signOut = async () => {
    try {
      await api.logout();
      onSignedOut();
    } catch (err) {
      toast(`退出登录失败，${err instanceof Error ? err.message : String(err)}`, true);
    }
  };

  return (
    <>
      <header className="topbar">
        <div className="topbar-inner">
          <Logo />
          <span className="version" title="OxMgr 引擎版本">v{session.version}</span>
          <EnvLabel label={session.label} color={session.label_color} />
          <span className="live" aria-live="polite">
            <span className={`live-dot${live.connection === "live" ? "" : " warn"}`} />
            {live.connection === "live" ? "已连接" : live.connection === "connecting" ? "连接中" : "重新连接中"} · {window.location.host}
          </span>
          <span className="spacer" />
          <label className="search">
            <SearchIcon />
            <span className="sr-only">搜索服务</span>
            <input
              ref={searchRef}
              type="search"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
              placeholder="搜索名称、程序或 PID"
            />
            <span className="kbd" aria-hidden="true">/</span>
          </label>
          <div className="top-actions">
          <Alerts events={allEvents} nowSecs={nowSecs + live.clockOffset} onOpen={openHistory} />
          <button type="button" className="btn btn-primary" disabled={!config || loading} onClick={() => setEditing("")}>
            <svg viewBox="0 0 16 16" width="16" height="16" stroke="currentColor" strokeWidth="1.8" aria-hidden="true">
              <path d="M8 2v12M2 8h12" />
            </svg>
            添加服务
          </button>
          {session.auth_required && (
            <button type="button" className="icon-btn" aria-label="退出登录" title="退出登录" onClick={signOut}>
              <LogoutIcon />
            </button>
          )}
          </div>
        </div>
      </header>

      <main className="page">
        <div className="page-head">
          <h1>本机服务</h1>
          <div className="config-actions">
            {updates.button}
            {desktop.management ? <button type="button" className="btn btn-sm" title="用记事本编辑，保存后请刷新配置"
              onClick={() => void desktop.openLocation("config").catch((err) => toast(errorText(err), true))}>打开 oxfile.toml</button>
              : <span className="meta">oxfile.toml</span>}
            <button className="btn btn-sm" type="button" disabled={loading || busy.size > 0}
              title="读取手动修改的配置，不会启动或重启服务" onClick={() => void reloadConfig()}>
              <RestartIcon width={14} height={14} />
              {loading ? "读取中…" : "刷新配置"}
            </button>
          </div>
        </div>
        {loadError && <div className="error-box" role="alert"><code>无法读取配置，请修正 oxfile.toml 后点击刷新配置。{"\n"}{loadError}</code></div>}

        <section className="kpis" aria-label="概览">
          <Kpi
            label="运行中"
            value={String(runningServices)}
            unit={`/ ${services.length}`}
            sub={counts.stopped + " 个服务已停止"}
          />
          <Kpi
            label="异常"
            value={String(issues.length)}
            tag={issues.map((p) => p.name).join(", ")}
            tagColor="var(--bad-text)"
            sub={issues.length ? "可打开日志排查" : "未发现服务异常"}
          />
          <Kpi
            label="CPU 占用"
            value={formatPercent(totalCpu).replace(" %", "")}
            unit="%"
            spark={sparkline(live.cpuHistory, 96, 32)}
            sparkColor="var(--accent)"
            sub={"近期峰值 " + formatPercent(Math.max(0, ...live.cpuHistory))}
          />
          <Kpi
            label="内存占用"
            value={formatBytes(totalMem).split(" ")[0] ?? "0"}
            unit={formatBytes(totalMem).split(" ")[1] ?? ""}
            spark={sparkline(live.memHistory, 96, 32)}
            sparkColor="var(--info)"
            sub="所有服务的常驻内存"
          />
        </section>

        <div className="toolbar">
          <div className="segmented" role="group" aria-label="按状态筛选">
            {FILTERS.map((f) => (
              <button key={f.id} type="button" aria-pressed={filter === f.id} onClick={() => setFilter(f.id)}>
                {f.label}
                <span className="count">{counts[f.id]}</span>
              </button>
            ))}
          </div>
          <span className="spacer" />
          {desktop.management && config && <button className="btn btn-sm" type="button"
            disabled={loading || busy.size > 0 || !groups.some((g) => g.processes.length)}
            onClick={() => setBatch({ items: groups.flatMap((g) => g.processes), revision: config.revision })}>
            批量操作
          </button>}
          {hasNamespaces && <label className="select-label">
            分组
            <select value={grouped ? "namespace" : "none"} onChange={(e) => setGrouped(e.target.value === "namespace")}>
              <option value="namespace">按命名空间</option>
              <option value="none">不分组</option>
            </select>
          </label>}
          <span className="last-update muted">
            {live.updatedAt ? "最近更新 " + clockTime(live.updatedAt / 1000) : "等待数据…"}
          </span>
        </div>

        {live.processes === null ? (
          <div className="card empty">正在连接 OxMgr…</div>
        ) : processes.length === 0 ? (
          <div className="card empty">
            暂无服务，点击「添加服务」保存第一项配置。
          </div>
        ) : (
          <ProcessTable
            groups={groups}
            grouped={grouped}
            nowSecs={nowSecs + live.clockOffset}
            busy={busy}
            onAction={onAction}
            onEdit={setEditing}
            onForget={desktop.management && config ? (p) => setConfirm({
              title: "移除 " + p.name + " 的旧登记？",
              body: "配置文件中已没有这项服务。移除已停止的运行记录会保留程序、数据和日志。",
              label: "移除记录",
              danger: true,
              run: async () => {
                try {
                  const next = await desktop.forget(config.revision, p.name, p.id);
                  setConfig(next);
                  await refreshProcesses().catch(() => {});
                  toast(next.message);
                } catch (err) {
                  toast(errorText(err), true);
                }
              },
            }) : undefined}
            onOpen={(process, tab) => setOpen({ name: process.name, tab })}
          />
        )}

        <section className="card events" aria-label="近期事件">
          <h2>近期事件</h2>
          {allEvents.length === 0 ? (
            <p className="muted" style={{ margin: 0, fontSize: 13 }}>服务启停和异常记录将显示在这里。</p>
          ) : (
            <div className="event-grid">
              {allEvents.slice(0, 8).map((event) => (
                <EventItem
                  key={eventKey(event)}
                  event={event}
                  onOpen={processes.some((p) => p.name === event.process?.name) ? () => openHistory(event.process!.name) : undefined}
                />
              ))}
            </div>
          )}
        </section>
      </main>

      {open && openProcess && (
        <ProcessDrawer
          process={openProcess}
          tab={open.tab}
          nowSecs={nowSecs + live.clockOffset}
          busy={busy.has(openProcess.name)}
          followLogs={live.followLogs}
          liveEvents={live.events}
          onTab={(tab) => setOpen({ name: openProcess.name, tab })}
          onAction={onAction}
          onClose={() => setOpen(null)}
        />
      )}

      {editing !== null && config && (
        <ServiceEditor
          initial={config.apps.find((app) => app.name === editing)}
          revision={config.revision}
          registered={!!live.processes?.some((p) => p.name === editing &&
            (!desktop.management || !!p.pid || ["running", "restarting", "scheduled"].includes(p.status)))}
          onClose={() => setEditing(null)}
          onSaved={(next) => {
            setConfig(next);
            if (desktop.management) void refreshProcesses().catch(() => {});
            setEditing(null);
            setQuery("");
            setFilter("all");
            toast(next.message);
          }}
        />
      )}

      {confirm && <ConfirmDialog confirm={confirm} onClose={() => setConfirm(null)} />}
      {batch && <BatchDialog items={batch.items} revision={batch.revision}
        onBusy={setBatchRunning} onClose={() => setBatch(null)} onRefresh={() => reloadConfig(false)} />}
      {desktop.management && <WindowExit waiting={batchRunning || busy.size > 0} />}

      <div className="toasts" role="status" aria-live="polite">
        {updates.notice}
        {toasts.map((t) => (
          <div key={t.id} className={`toast${t.bad ? " bad" : ""}`}>
            <span>{t.text}</span>
            {t.bad && <button type="button" className="icon-btn" aria-label="关闭错误提示" onClick={() => setToasts((prev) => prev.filter((item) => item.id !== t.id))}><CloseIcon /></button>}
          </div>
        ))}
      </div>
    </>
  );
}

function Kpi(props: {
  label: string;
  value: string;
  unit?: string;
  tag?: string;
  tagColor?: string;
  sub: string;
  spark?: string;
  sparkColor?: string;
}) {
  return (
    <div className="card kpi">
      <div className="kpi-top">
        <span className="kpi-label">{props.label}</span>
        {props.tag && (
          <span className="kpi-tag" style={props.tagColor ? { color: props.tagColor } : undefined}>
            {props.tag}
          </span>
        )}
      </div>
      <div className="kpi-row">
        <span className="kpi-value">
          {props.value}
          {props.unit && <small>{props.unit}</small>}
        </span>
        {props.spark && <Sparkline points={props.spark} color={props.sparkColor ?? "var(--accent)"} />}
      </div>
      <div className="kpi-sub">{props.sub}</div>
    </div>
  );
}

function EventItem({ event, onOpen }: { event: BusEvent; onOpen?: () => void }) {
  const view = describeEvent(event);
  const name = event.process?.name ?? "管理器";
  const content = (
    <>
      <time>{clockTime(event.at)}</time>
      <p title={`${name} ${view.label}${view.detail ? `, ${view.detail}` : ""}`}>
        <span className={`kind ${view.tone}`}>{view.label}</span>
        {name}
        {view.detail && <span className="muted"> · {view.detail}</span>}
      </p>
    </>
  );
  return onOpen ? (
    <button type="button" className="event" onClick={onOpen}>
      {content}
    </button>
  ) : (
    <div className="event">{content}</div>
  );
}

function ConfirmDialog({ confirm, onClose }: { confirm: Confirm; onClose: () => void }) {
  const [running, setRunning] = useState(false);
  const dialog = useRef<HTMLDivElement>(null);
  const cancelRef = useRef<HTMLButtonElement>(null);
  const confirmRef = useRef<HTMLButtonElement>(null);
  // Destructive actions start on Cancel; an action in flight cannot be dismissed.
  useModal(dialog, onClose, { dismissible: !running, initialFocus: confirm.danger ? cancelRef : confirmRef });

  const go = async () => {
    setRunning(true);
    await confirm.run();
    onClose();
  };

  return (
    <div className="overlay center" onClick={() => !running && onClose()}>
      <div
        ref={dialog}
        className="dialog"
        role="alertdialog"
        aria-modal="true"
        aria-labelledby="confirm-title"
        aria-describedby="confirm-body"
        onClick={(event) => event.stopPropagation()}
      >
        <h2 id="confirm-title">{confirm.title}</h2>
        <p id="confirm-body">{confirm.body}</p>
        <div className="dialog-actions">
          <button ref={cancelRef} type="button" className="btn" disabled={running} onClick={onClose}>
            取消
          </button>
          <button
            ref={confirmRef}
            type="button"
            className={`btn ${confirm.danger ? "btn-danger" : "btn-primary"}`}
            disabled={running}
            onClick={go}
          >
            {running ? "正在执行…" : confirm.label}
          </button>
        </div>
      </div>
    </div>
  );
}
