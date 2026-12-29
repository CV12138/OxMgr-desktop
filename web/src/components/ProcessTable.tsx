import { Fragment, type MouseEvent } from "react";
import { commandLine, formatBytes, formatPercent, ISSUE_STATUSES, relativeTime, statusLabel, uptime } from "../format";
import { stripAnsi } from "../ansi";
import type { Action, ManagedProcess } from "../types";
import { AlertIcon, ClockIcon, PlayIcon, RestartIcon, StopIcon, TerminalIcon } from "./Icons";
import type { DrawerTab } from "./ProcessDrawer";

export interface ProcessGroup {
  name: string;
  processes: ManagedProcess[];
}

interface Props {
  groups: ProcessGroup[];
  grouped: boolean;
  nowSecs: number;
  busy: Set<string>;
  onAction: (process: ManagedProcess, action: Action) => void;
  onEdit: (name: string) => void;
  onForget?: (process: ManagedProcess) => void;
  onOpen: (process: ManagedProcess, tab: DrawerTab) => void;
}

export function ProcessTable({ groups, grouped, nowSecs, busy, onAction, onEdit, onOpen, onForget }: Props) {
  const total = groups.reduce((sum, group) => sum + group.processes.length, 0);

  return (
    <div className="card table-wrap">
      <table className="procs">
        <thead>
          <tr>
            <th scope="col">服务名称</th>
            <th scope="col">状态</th>
            <th scope="col" className="num">PID</th>
            <th scope="col" className="num">运行时长</th>
            <th scope="col">CPU</th>
            <th scope="col" className="num">内存</th>
            <th scope="col" className="num">重启次数</th>
            <th scope="col">健康检查</th>
            <th scope="col" style={{ textAlign: "right" }}>操作</th>
          </tr>
        </thead>
        {total === 0 && (
          <tbody>
            <tr>
              <td colSpan={9} className="empty">没有符合条件的服务。</td>
            </tr>
          </tbody>
        )}
        {groups.map((group) => (
          <tbody key={group.name}>
            {grouped && (
              <tr className="group-row">
                <td colSpan={9}>
                  {group.name} <span className="muted">· {group.processes.length}</span>
                </td>
              </tr>
            )}
            {group.processes.map((process) => (
              <Row
                onEdit={onEdit}
                onForget={onForget}
                key={process.id}
                process={process}
                nowSecs={nowSecs}
                busy={busy.has(process.name)}
                onAction={onAction}
                onOpen={onOpen}
              />
            ))}
          </tbody>
        ))}
      </table>
    </div>
  );
}

function Row({
  process,
  nowSecs,
  busy,
  onAction,
  onOpen,
  onEdit,
  onForget,
}: {
  process: ManagedProcess;
  nowSecs: number;
  busy: boolean;
  onAction: Props["onAction"];
  onOpen: Props["onOpen"];
  onEdit: Props["onEdit"];
  onForget: Props["onForget"];
}) {
  const running = process.status === "running" || process.status === "restarting" || process.status === "scheduled";
  const job = Boolean(process.schedule);
  const paused = job && process.desired_state === "stopped";
  const lastRun = process.job_runs?.at(-1);
  const failed = ISSUE_STATUSES.includes(process.status) || (job && lastRun !== undefined && !lastRun.success);
  const error = failed ? process.last_error ?? process.last_health_error : running ? process.last_error : null;
  const cpuWidth = Math.min(100, Math.max(process.pid ? 3 : 0, process.cpu_percent * 4));
  const stop = (event: MouseEvent<HTMLTableCellElement>) => event.stopPropagation();

  return (
    <Fragment>
      <tr className="row" onClick={() => onOpen(process, "details")}>
        <td>
          <div className="proc-name" title={process.name}>{process.name}{!process.configured && <small>仅运行记录</small>}</div>
          {process.pending && <span className="pending-change" title="自动重启沿用原配置，手动重启或重排计划后生效">{job ? "重排后生效" : "手动重启后生效"}</span>}
          <div className="proc-cmd" title={commandLine(process)}>{commandLine(process)}</div>
        </td>
        <td>
          <span className={`pill ${paused ? "stopped" : process.status}`}>
            <span className="dot" />
            {paused ? "暂停" : statusLabel(process.status)}
          </span>
          {process.last_stop_method === "forced" && <div className="forced-stop">上次强制结束</div>}
          {process.last_stop_method === "interrupted" && <div className="forced-stop" title="未确认正常收尾">上次中断退出</div>}
          {process.cron_restart && <div className="job-tag" title="定时重启（UTC）">
            <ClockIcon width={12} height={12} />重启 {process.cron_restart}
          </div>}
          {job && (
            <div className="job-tag" title={`定时执行 "${process.schedule}"`}>
              <ClockIcon width={12} height={12} />
              {process.schedule}
            </div>
          )}
        </td>
        <td className="num">{process.pid ?? "-"}</td>
        <td className="num">
          {job && !process.pid ? (
            <span className="next-run" title="下次执行">
              {paused || !process.next_run_at ? "-" : relativeTime(process.next_run_at, nowSecs)}
            </span>
          ) : (
            uptime(process, nowSecs)
          )}
        </td>
        <td>
          <div className="cpu-cell">
            <div className="bar" aria-hidden="true">
              <span className={process.cpu_percent > 25 ? "hot" : undefined} style={{ width: `${cpuWidth}%` }} />
            </div>
            <span className="mono" style={{ fontSize: 12, width: 52, textAlign: "right", color: "#d4d4d8" }}>
              {formatPercent(process.cpu_percent)}
            </span>
          </div>
        </td>
        <td className="num">{formatBytes(process.memory_bytes)}</td>
        <td className="num">
          {process.id < 0 ? "-" : process.restart_count}
        </td>
        <td>
          {job ? (
            <span className={`health ${lastRun ? (lastRun.success ? "healthy" : "unhealthy") : "unknown"}`}>
              {lastRun ? (lastRun.success ? "成功" : "失败") : "未执行"}
            </span>
          ) : (
            <span className={`health ${process.health_status}`}>{{ healthy: "正常", unhealthy: "异常", unknown: "未检测" }[process.health_status]}</span>
          )}
        </td>
        <td onClick={stop}>
          <div className="actions">
            <button type="button" className="btn btn-sm run-action" disabled={busy || !process.configured}
              title={process.configured ? "使用已保存的配置" : "未在 oxfile.toml 中登记"}
              onClick={() => onAction(process, running ? "restart" : "start")}>
              {running ? <RestartIcon width={14} height={14} /> : <PlayIcon width={14} height={14} />}
              {job ? (running ? "重排计划" : "启用计划") : running ? "重启" : "启动"}
            </button>
            <button type="button" className="btn btn-sm btn-danger" disabled={busy || !running}
              onClick={() => onAction(process, "stop")}>
              <StopIcon width={12} height={12} />
              {job ? "暂停计划" : "停止"}
            </button>
            <button type="button" className="btn btn-sm" onClick={() => onOpen(process, "logs")}>
              <TerminalIcon width={14} height={14} />
              日志
            </button>
            {onForget && !process.configured ? (
              <button type="button" className="btn btn-sm" disabled={busy || running || !!process.pid}
                title={running ? "请先停止服务" : "移除文件中已不存在的登记"} onClick={() => onForget(process)}>
                移除记录
              </button>
            ) : <button type="button" className="btn btn-sm" disabled={!process.configured || busy}
              title={process.configured ? "编辑配置" : "未在 oxfile.toml 中登记"} onClick={() => onEdit(process.name)}>
              编辑
            </button>}
          </div>
        </td>
      </tr>
      {error && (
        <tr className="error-row">
          <td colSpan={9}>
            <div className="error-box">
              <AlertIcon width={16} height={16} style={{ color: "var(--bad)", flex: "none" }} />
              <code>{lastLines(stripAnsi(error), 3)}</code>
              {process.last_exit_code !== null && <span className="muted">退出码 {process.last_exit_code}</span>}
              <button type="button" className="link-btn" onClick={() => onOpen(process, job ? "history" : "logs")}>
                {job ? "查看记录" : "查看错误日志"}
              </button>
            </div>
          </td>
        </tr>
      )}
    </Fragment>
  );
}

function lastLines(text: string, count: number): string {
  return text.trim().split("\n").slice(-count).join("\n");
}
