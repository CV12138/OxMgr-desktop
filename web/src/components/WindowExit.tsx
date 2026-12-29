import { useEffect, useRef, useState } from "react";
import { desktop, errorText } from "../desktop";
import { forceWarning, interruptWarning } from "../format";
import { useModal } from "../useModal";

export function WindowExit({ waiting }: { waiting: boolean }) {
  const [open, setOpen] = useState(false);
  useEffect(() => {
    const show = () => setOpen(true);
    window.addEventListener("ox-close", show);
    void desktop.windowReady().catch(() => {});
    return () => window.removeEventListener("ox-close", show);
  }, []);
  if (!open) return null;
  const dismiss = () => setOpen(false);
  return waiting ? <PendingDialog dismiss={dismiss} /> : <Dialog dismiss={dismiss} />;
}

function PendingDialog({ dismiss }: { dismiss: () => void }) {
  const container = useRef<HTMLDivElement>(null);
  useModal(container, dismiss);
  return <div className="overlay center exit-overlay">
    <div ref={container} className="dialog" role="alertdialog" aria-modal="true" aria-labelledby="wait-title">
      <h2 id="wait-title">正在处理服务操作</h2>
      <p>操作结束后会重新核对运行列表，再显示退出选项。</p>
      <div className="dialog-actions">
        <button type="button" className="btn" onClick={dismiss}>取消退出</button>
      </div>
    </div>
  </div>;
}

function Dialog({ dismiss }: { dismiss: () => void }) {
  const [state, setState] = useState<Awaited<ReturnType<typeof desktop.exitState>>>();
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const container = useRef<HTMLDivElement>(null);
  useModal(container, dismiss, { dismissible: !busy });
  useEffect(() => {
    void desktop.exitState().then(setState).catch((err) => setError(errorText(err)));
  }, []);
  const exit = async (scope: "owned" | "all") => {
    setBusy(true);
    try { await desktop.exit(scope); }
    catch (err) {
      setError(errorText(err));
      setState(undefined);
      setBusy(false);
    }
  };
  return <div className="overlay center exit-overlay">
    <div ref={container} className="dialog" role="alertdialog" aria-modal="true" aria-labelledby="exit-title">
      <h2 id="exit-title">关闭 OxMgr Desktop</h2>
      {error ? <div className="error-box" role="alert">{error} 请取消后重试，或仅关闭窗口。</div>
        : !state ? <p>正在核对运行状态…</p>
        : state.all.length === 0 ? <p>当前没有运行中的服务。退出管理器会同时关闭后台进程。</p>
        : <>
          <p>运行中的服务和已启用的计划包括 {state.all.join("、")}。</p>
          {state.owned.length > 0 && <p>本次窗口启动了 {state.owned.join("、")}。</p>}
          <p>仅关闭窗口会保留后台服务和计划。选择停止时，各服务会按启动时的配置停机。</p>
          {state.generic && <p>{interruptWarning}</p>}
          {state.force?.length > 0 && <strong className="force-warning">{state.force.join("、")} 已允许强制结束。{forceWarning}</strong>}
        </>}
      <div className="dialog-actions">
        <button type="button" className="btn" disabled={busy} onClick={dismiss}>取消</button>
        <button type="button" className="btn btn-primary" disabled={busy} onClick={() => void desktop.closeWindow()}>仅关闭窗口</button>
        {state && state.owned.length > 0 && state.owned.length < state.all.length &&
          <button type="button" className="btn" disabled={busy} onClick={() => void exit("owned")}>停止本次并关闭</button>}
        {state && <button type="button" className="btn btn-danger" disabled={busy} onClick={() => void exit("all")}>
          {busy ? "正在退出…" : state.all.length === 0 ? "退出管理器" : state.all.length === state.owned.length ? "停止本次并退出" : "全部停止并退出"}
        </button>}
      </div>
    </div>
  </div>;
}
