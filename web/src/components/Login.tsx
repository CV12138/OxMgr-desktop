import { useEffect, useState, type FormEvent } from "react";
import { api, ApiError } from "../api";
import type { Session } from "../types";
import { EnvLabel } from "./EnvLabel";
import { EyeIcon, InfoIcon, LockIcon, Logo } from "./Icons";

export function Login({ session, onSignedIn }: { session: Session; onSignedIn: () => void }) {
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [remember, setRemember] = useState(true);
  const [reveal, setReveal] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [invalid, setInvalid] = useState(false);
  const [lockedFor, setLockedFor] = useState(0);

  useEffect(() => {
    if (lockedFor <= 0) return;
    const timer = window.setTimeout(() => setLockedFor((s) => s - 1), 1000);
    return () => window.clearTimeout(timer);
  }, [lockedFor]);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (busy || lockedFor > 0) return;
    setBusy(true);
    setError(null);
    setInvalid(false);
    try {
      await api.login(username, password, remember);
      onSignedIn();
    } catch (err) {
      const apiError = err instanceof ApiError ? err : null;
      if (apiError?.status === 429) {
        setLockedFor(apiError.retryAfter ?? 30);
      } else if (apiError?.status === 401) {
        setInvalid(true);
        setPassword("");
      }
      setError(apiError?.message ?? "无法连接 OxMgr。");
    } finally {
      setBusy(false);
    }
  };

  const plainHttp = window.location.protocol === "http:" && !["localhost", "127.0.0.1", "[::1]"].includes(window.location.hostname);
  const buttonText = busy ? "正在登录…" : lockedFor > 0 ? `锁定中 · ${lockedFor} s` : "登录";

  return (
    <main className="login-page">
      <div className="login">
        <div className="login-top">
          <Logo />
          <EnvLabel label={session.label} color={session.label_color} />
        </div>

        <form className="card login-card" onSubmit={submit} noValidate>
          <div>
            <div className="eyebrow">网页面板</div>
            <h1>登录</h1>
            <p>
              连接管理器 <span className="mono" style={{ color: "#d4d4d8" }}>{window.location.host}</span>
            </p>
          </div>

          {error && (
            <div className="alert" role="alert">
              <InfoIcon width={16} height={16} style={{ flex: "none", marginTop: 1, color: "var(--bad)" }} />
              <span>{lockedFor > 0 ? `登录失败次数过多，请在 ${lockedFor} 秒后再试。` : error}</span>
            </div>
          )}

          <div className="field">
            <label htmlFor="username">用户名</label>
            <div className="input">
              <input
                id="username"
                autoComplete="username"
                autoFocus
                value={username}
                onChange={(e) => setUsername(e.target.value)}
                required
              />
            </div>
          </div>

          <div className="field">
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "baseline" }}>
              <label htmlFor="password">密码</label>
              <span className="hint">OXMGR_DASHBOARD_PASS</span>
            </div>
            <div className={`input${invalid ? " invalid" : ""}`}>
              <input
                id="password"
                type={reveal ? "text" : "password"}
                autoComplete="current-password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                aria-invalid={invalid}
                required
              />
              <button
                type="button"
                className="icon-btn"
                aria-label={reveal ? "隐藏密码" : "显示密码"}
                aria-pressed={reveal}
                onClick={() => setReveal((v) => !v)}
              >
                <EyeIcon width={16} height={16} />
              </button>
            </div>
          </div>

          <label className="check" style={{ fontSize: 13 }}>
            <input type="checkbox" checked={remember} onChange={(e) => setRemember(e.target.checked)} />
            保持登录 12 小时
          </label>

          <button
            type="submit"
            className="btn btn-primary btn-block"
            disabled={busy || lockedFor > 0 || !username || !password}
          >
            {buttonText}
          </button>
        </form>

        {plainHttp && (
          <div className="notice">
            <LockIcon width={16} height={16} style={{ flex: "none", marginTop: 1, color: "var(--warn)" }} />
            <span>
              当前使用明文 HTTP，请只在本机访问。
            </span>
          </div>
        )}

        <div className="login-foot">
          <span>oxmgr v{session.version}</span>

        </div>
      </div>
    </main>
  );
}
