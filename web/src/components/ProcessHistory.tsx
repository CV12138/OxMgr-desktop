import { useEffect, useMemo, useState } from "react";
import { api } from "../api";
import { stripAnsi } from "../ansi";
import { describeEvent, eventKey } from "../events";
import { formatDuration, relativeTime, shortDateTime } from "../format";
import type { BusEvent, JobRun, ManagedProcess } from "../types";

interface Props {
  process: ManagedProcess;
  nowSecs: number;
  /** Events that arrived over the live socket since the page loaded. */
  liveEvents: BusEvent[];
}

export function ProcessHistory({ process, nowSecs, liveEvents }: Props) {
  const [saved, setSaved] = useState<BusEvent[] | null>(null);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    let cancelled = false;
    setSaved(null);
    setFailed(false);
    api
      .history(process.name, 200)
      .then((events) => !cancelled && setSaved(events))
      .catch(() => {
        if (cancelled) return;
        setFailed(true);
        setSaved([]);
      });
    return () => {
      cancelled = true;
    };
  }, [process.name]);

  const events = useMemo(() => {
    const seen = new Set<string>();
    const merged: BusEvent[] = [];
    const live = liveEvents.filter((event) => event.process?.name === process.name);
    for (const event of [...live, ...(saved ?? [])]) {
      // "starting" is always followed by "started"; a job run is summed up by
      // its job:finished event, so its start events are noise.
      if (event.event === "process:started") continue;
      if (process.schedule && event.event === "process:online") continue;
      const key = eventKey(event);
      if (seen.has(key)) continue;
      seen.add(key);
      merged.push(event);
    }
    return merged.sort((a, b) => b.at - a.at);
  }, [saved, liveEvents, process.name, process.schedule]);

  return (
    <div className="history">
      {process.schedule && <JobSummary process={process} nowSecs={nowSecs} />}

      <section className="timeline-wrap" aria-label="历史事件">
        <div className="history-head">
          <h3 className="section-title">历史事件</h3>
          <span className="muted">{saved === null ? "读取中…" : `${events.length} 条事件`}</span>
        </div>
        {failed && <p className="muted">读取历史记录失败，当前只显示实时事件。</p>}
        {saved !== null && events.length === 0 ? (
          <p className="history-empty">
            {process.name} 暂无记录。服务启停与健康检查等事件会在这里显示。
          </p>
        ) : (
          <ol className="timeline">
            {events.map((event) => (
              <TimelineItem key={eventKey(event)} event={event} nowSecs={nowSecs} />
            ))}
          </ol>
        )}
      </section>
    </div>
  );
}

function TimelineItem({ event, nowSecs }: { event: BusEvent; nowSecs: number }) {
  const view = describeEvent(event);
  const tail = (event.data?.stderr_tail ?? []).map(stripAnsi);
  return (
    <li className={`tl-item ${view.tone}`}>
      <span className="tl-dot" aria-hidden="true" />
      <div className="tl-body">
        <div className="tl-line">
          <strong>{view.label}</strong>
          {view.detail && <span className="tl-detail">{view.detail}</span>}
          <time dateTime={new Date(event.at * 1000).toISOString()} title={shortDateTime(event.at)}>
            {relativeTime(event.at, nowSecs)}
          </time>
        </div>
        {tail.length > 0 && (
          <details className="tl-stderr">
            <summary>错误输出，最后 {tail.length} 行</summary>
            <pre>{tail.join("\n")}</pre>
          </details>
        )}
      </div>
    </li>
  );
}

function JobSummary({ process, nowSecs }: { process: ManagedProcess; nowSecs: number }) {
  const runs = process.job_runs ?? [];
  const last = runs.at(-1);
  const ok = runs.filter((run) => run.success).length;
  const average = runs.length ? Math.round(runs.reduce((sum, run) => sum + run.duration_secs, 0) / runs.length) : 0;
  const paused = process.desired_state === "stopped";

  return (
    <section className="job-summary" aria-label="执行计划">
      <div className="job-facts">
        <div>
          <span className="job-label">执行计划</span>
          <code className="job-cron">{process.schedule}</code>
        </div>
        <div>
          <span className="job-label">下次执行</span>
          <strong>
            {paused ? "暂停" : process.next_run_at ? relativeTime(process.next_run_at, nowSecs) : "-"}
          </strong>
          {!paused && process.next_run_at && <span className="muted">{shortDateTime(process.next_run_at)}</span>}
        </div>
        <div>
          <span className="job-label">上次执行</span>
          {last ? (
            <>
              <strong className={last.success ? "ok-text" : "bad-text"}>{last.success ? "成功" : "失败"}</strong>
              <span className="muted">{relativeTime(last.finished_at, nowSecs)}</span>
            </>
          ) : (
            <strong>未运行</strong>
          )}
        </div>
        <div>
          <span className="job-label">成功率</span>
          <strong>{runs.length ? `${ok} / ${runs.length}` : "-"}</strong>
          {runs.length > 0 && <span className="muted">平均 {formatDuration(average)}</span>}
        </div>
      </div>
      {runs.length > 0 && <RunsChart runs={runs} nowSecs={nowSecs} />}
    </section>
  );
}

function RunsChart({ runs, nowSecs }: { runs: JobRun[]; nowSecs: number }) {
  const longest = Math.max(1, ...runs.map((run) => run.duration_secs));
  return (
    <div className="runs">
      <div className="runs-chart" role="list" aria-label={`最近 ${runs.length} 次执行`}>
        {runs.map((run) => {
          const label = `${run.success ? "成功" : "失败"} ${relativeTime(run.finished_at, nowSecs)}，耗时 ${formatDuration(run.duration_secs)}${run.exit_code !== null ? `，退出码 ${run.exit_code}` : ""}${run.trigger === "manual" ? "，手动执行" : ""}`;
          return (
            <span
              key={`${run.started_at}-${run.finished_at}`}
              role="listitem"
              className={`run-bar ${run.success ? "ok" : "bad"}${run.trigger === "manual" ? " manual" : ""}`}
              style={{ height: `${Math.max(10, (run.duration_secs / longest) * 100)}%` }}
              title={label}
              aria-label={label}
            />
          );
        })}
      </div>
      <div className="runs-axis">
        <span>{shortDateTime(runs[0]!.started_at)}</span>
        <span>柱高表示执行时间，最长 {formatDuration(longest)}</span>
        <span>最近</span>
      </div>
    </div>
  );
}
