import { useRef, useState } from "react";
import { desktop, errorText } from "../desktop";
import { forceWarning, interruptWarning, statusLabel } from "../format";
import type { Action, ManagedProcess } from "../types";
import { useModal } from "../useModal";

interface Props {
  items: ManagedProcess[];
  revision: string;
  onClose: () => void;
  onBusy: (busy: boolean) => void;
  onRefresh: () => Promise<void>;
}

const labels = { start: "启动", stop: "停止", restart: "重启" };

function eligible(p: ManagedProcess, action: Action) {
  const active = !!p.pid || ["running", "restarting", "scheduled"].includes(p.status);
  if (action === "start") return p.configured && !active;
  return active && (p.configured || action === "stop");
}

export function BatchDialog({ items, revision, onClose, onRefresh, onBusy }: Props) {
  const container = useRef<HTMLDivElement>(null);
  const [action, setAction] = useState<Action>("start");
  const [selected, setSelected] = useState(new Set<string>());
  const [stage, setStage] = useState<"select" | "confirm" | "running" | "done">("select");
  const [report, setReport] = useState<Record<string, { ok: boolean; text: string }>>({});
  const choosing = stage === "select";
  const busy = stage === "running";
  const visible = items.filter((item) => eligible(item, action));
  const targets = visible.filter((p) => selected.has(p.name));
  const verb = labels[action];
  const stopping = action === "start" ? [] : targets.filter(p => p.pid);
  const force = stopping.filter(p => p.allow_force_kill);
  const all = !!visible.length && targets.length === visible.length;
  useModal(container, onClose, { dismissible: !busy });
  const run = async () => {
    onBusy(true);
    setStage("running");
    for (const p of targets) {
      try {
        const result = await desktop.action(revision, p, action);
        setReport((last) => ({ ...last, [p.name]: { ok: true, text: result.message } }));
      } catch (err) {
        setReport((last) => ({ ...last, [p.name]: { ok: false, text: errorText(err) } }));
      }
    }
    await onRefresh();
    setStage("done");
    onBusy(false);
  };
  const successCount = Object.values(report).filter((item) => item.ok).length;
  return <div className="overlay center">
    <div className="dialog batch-dialog" ref={container} role="dialog" aria-modal="true" aria-labelledby="batch-title">
      <h2 id="batch-title">批量操作</h2>
      {choosing ? <>
        <div className="segmented" role="group" aria-label="选择操作">
          {(["start", "stop", "restart"] as const).map((key) =>
            <button type="button" key={key} aria-pressed={key === action} onClick={() => {
              setAction(key);
              setSelected(new Set());
            }}>{labels[key]}</button>)}
        </div>
        <p>仅显示打开窗口时符合当前列表筛选条件、可{verb}的服务。</p>
        <label className="check"><input type="checkbox" disabled={!visible.length} checked={all}
          onChange={() => setSelected(new Set(all ? [] : visible.map((p) => p.name)))} />
          全选（{targets.length} / {visible.length}）</label>
      </> : stage === "done" ?
        <p role="status">已完成，成功 {successCount} 项，失败 {targets.length - successCount} 项。</p> :
        <p>将按列表顺序逐项{verb} {targets.length} 个服务。单项失败后继续处理其余服务。
          {stopping.some(p => p.stop_method === "custom") && "请核对自定义停止命令指向各自实例。"}
          {stopping.some(p => p.stop_method === "generic") && interruptWarning}
          {force.length > 0 && <strong className="force-warning">{force.map(p => p.name).join("、")} 已允许强制结束。{forceWarning}</strong>}
        </p>}
      <div className="batch-list">
        {(choosing ? visible : targets).map((p) => <label key={p.name}>
          {choosing && <input type="checkbox" checked={selected.has(p.name)} onChange={() => {
            const next = new Set(selected);
            if (next.has(p.name)) next.delete(p.name);
            else next.add(p.name);
            setSelected(next);
          }} />}
          <strong>{p.name}</strong>
          <span className={report[p.name]?.ok === false ? "batch-error" : "muted"}>
            {Object.hasOwn(report, p.name) ? report[p.name]?.text : busy ? "等待结果…" : statusLabel(p.status)}
          </span>
        </label>)}
        {choosing && !visible.length && <p>当前没有可{verb}的服务。</p>}
      </div>
      <div className="dialog-actions">
        <button className="btn" disabled={busy} onClick={onClose}>{stage === "done" ? "完成" : "取消"}</button>
        {choosing && <button className="btn btn-primary" disabled={!targets.length} onClick={() => setStage("confirm")}>下一步</button>}
        {stage === "confirm" && <>
          <button className="btn" onClick={() => setStage("select")}>返回</button>
          <button className={action === "start" ? "btn btn-primary" : "btn btn-danger"} onClick={() => void run()}>确认{verb}</button>
        </>}
      </div>
    </div>
  </div>;
}
