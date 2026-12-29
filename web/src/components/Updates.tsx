import { useCallback, useEffect, useRef, useState } from "react";
import { desktop } from "../desktop";
import { CloseIcon } from "./Icons";

export function useUpdates() {
  const [version, setVersion] = useState("");
  const [label, setLabel] = useState("");
  const [busy, setBusy] = useState(false);
  const [openFailed, setOpenFailed] = useState(false);
  const started = useRef(false);

  const check = useCallback(async (manual: boolean) => {
    if (!desktop.supportsUpdates) return;
    setBusy(true);
    if (manual) setLabel("检查中…");
    try {
      const result = await desktop.checkUpdates(manual);
      if (result.status === "available" && result.version) {
        setVersion(result.version);
        setOpenFailed(false);
        setLabel("");
      } else if (result.status === "unpublished" || result.status === "current") {
        setVersion("");
        if (manual) setLabel(result.status === "unpublished" ? "暂无正式版" : "已是最新");
      } else if (manual) {
        setLabel("稍后重试");
      }
    } catch {
      if (manual) setLabel("稍后重试");
    } finally {
      setBusy(false);
    }
  }, []);

  useEffect(() => {
    if (started.current) return;
    started.current = true;
    void check(false);
  }, [check]);

  useEffect(() => {
    if (!label || busy) return;
    const timer = window.setTimeout(() => setLabel(""), 3500);
    return () => window.clearTimeout(timer);
  }, [busy, label]);

  return {
    button: desktop.supportsUpdates && (
      <button type="button" className="btn btn-sm check-update" title="检查 OxMgr Desktop 正式版本"
        disabled={busy} onClick={() => void check(true)}>
        {label || "检查更新"}
      </button>
    ),
    notice: version && (
      <div className="toast update">
        <div className="update-details">
          <strong>桌面版 {version} 可用</strong>
          <button type="button" className="update-link" onClick={async () => {
            const opened = await desktop.openRelease().catch(() => false);
            setOpenFailed(!opened);
          }}>
            {openFailed ? "未能打开浏览器，点击重试" : "在浏览器中查看发布说明 ↗"}
          </button>
        </div>
        <button type="button" className="icon-btn" aria-label="关闭更新提示" onClick={() => setVersion("")}>
          <CloseIcon />
        </button>
      </div>
    ),
  };
}
