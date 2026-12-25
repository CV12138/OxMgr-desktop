import { useRef, useState, type FormEvent } from "react";
import { desktop, errorText, type ConfigSnapshot, type ServiceConfig } from "../desktop";
import { useModal } from "../useModal";
import { CloseIcon } from "./Icons";

interface Props {
  initial?: ServiceConfig;
  revision: string;
  registered: boolean;
  onClose: () => void;
  onSaved: (config: ConfigSnapshot) => void;
}

function parseEnv(text: string) {
  const entries: [string, string][] = [];
  const keys = new Set<string>();
  for (const [index, line] of text.split(/\r?\n/).entries()) {
    if (!line.trim()) continue;
    const equal = line.indexOf("=");
    const key = line.slice(0, equal).trim();
    if (equal < 1 || !key) throw new Error("第 " + (index + 1) + " 行环境变量需要使用 KEY=VALUE 格式。");
    if (keys.has(key.toUpperCase())) throw new Error("环境变量重复，请检查 " + key + "。");
    keys.add(key.toUpperCase());
    entries.push([key, line.slice(equal + 1)]);
  }
  return Object.fromEntries(entries);
}

function envText(env: Record<string, string>) {
  return Object.entries(env).map(([k, v]) => k + "=" + v).join("\n");
}

export function ServiceEditor({ initial, revision, registered, onClose, onSaved }: Props) {
  const form = useRef<HTMLFormElement>(null);
  const nameField = useRef<HTMLInputElement>(null);
  const programField = useRef<HTMLInputElement>(null);
  const [name, setName] = useState(initial?.name ?? "");
  const [program, setProgram] = useState(initial?.program ?? "");
  const [args, setArgs] = useState(initial?.args ?? "");
  const [cwd, setCwd] = useState(initial?.cwd ?? "");
  const [policy, setPolicy] = useState<ServiceConfig["restart_policy"]>(initial?.restart_policy ?? "never");
  const [env, setEnv] = useState(() => envText(initial?.env ?? {}));
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const multiline = Object.values(initial?.env ?? {}).some((v) => /[\r\n]/.test(v));
  useModal(form, onClose, { dismissible: !busy, initialFocus: registered ? programField : nameField });

  const pick = async (kind: "program" | "directory") => {
    setError("");
    try {
      const path = await desktop.pick(kind);
      if (!path) return;
      if (kind === "directory") setCwd(path);
      else {
        setProgram(path);
        const parent = path.slice(0, Math.max(path.lastIndexOf("/"), path.lastIndexOf("\\")));
        if (!cwd.trim()) setCwd(/^[a-z]:$/i.test(parent) ? parent + "/" : parent);
      }
    } catch (err) {
      setError(errorText(err));
    }
  };

  const setTemp = () => {
    try {
      const directory = cwd.trim().replace(/[\\/]+$/, "") + "/tmp";
      const variables = parseEnv(env);
      for (const key of ["TEMP", "TMP"]) {
        const current = Object.keys(variables).find((k) => k.toUpperCase() === key);
        variables[current ?? key] = directory;
      }
      setEnv(envText(variables));
      setError("");
    } catch (err) {
      setError(errorText(err));
    }
  };

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      const config = await desktop.save(revision, initial?.name ?? "", {
        name: name.trim(), program: program.trim(), cwd: cwd.trim(), args: args.trim(),
        restart_policy: policy, env: multiline && initial ? initial.env : parseEnv(env),
      });
      onSaved(config);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="overlay center">
      <form className="dialog service-editor" ref={form} role="dialog" aria-modal="true" aria-labelledby="edit-title"
        autoComplete="off" onSubmit={submit} spellCheck={false}>
        <div className="edit-head">
          <h2 id="edit-title">{initial ? "编辑服务" : "添加服务"}</h2>
          <code className="version">oxfile.toml</code>
          <span className="spacer" />
          <button className="icon-btn" type="button" aria-label="关闭" disabled={busy} onClick={onClose}><CloseIcon /></button>
        </div>
        <div className="edit-scroll">
        <fieldset className="edit-body" disabled={busy}>
          <div className="edit-pair">
            <div className="field">
              <label htmlFor="name">服务名称</label>
              <input id="name" ref={nameField} value={name} onChange={(e) => setName(e.target.value)}
                required readOnly={registered} placeholder="例如 qdrant" />
              <span className="hint">{registered ? "已在 OxMgr 登记，名称不可更改" : "英文字母、数字、短横线或下划线"}</span>
            </div>
            <div className="field">
              <label htmlFor="policy">重启策略</label>
              <select id="policy" value={policy} onChange={(e) => setPolicy(e.target.value as ServiceConfig["restart_policy"])}>
                <option value="never">从不自动重启</option>
                <option value="on_failure">仅失败时重启</option>
                <option value="always">总是重启</option>
              </select>
            </div>
          </div>
          <div className="field">
            <label htmlFor="program">程序路径</label>
            <div className="edit-path">
              <input id="program" ref={programField} value={program} required placeholder="D:/services/qdrant/qdrant.exe"
                onChange={(e) => setProgram(e.target.value)} />
              <button type="button" className="btn" onClick={() => void pick("program")}>选择程序</button>
            </div>
          </div>
          <div className="field">
            <label htmlFor="args">启动参数</label>
            <input id="args" value={args} onChange={(e) => setArgs(e.target.value)} placeholder="--config-path 'D:/services/qdrant/config.yaml'" />
            <span className="hint">参数路径建议用 /，含空格时加引号。脚本可选 powershell.exe 配合 -NoProfile -File 'D:/work/start.ps1'，或 cmd.exe 配合 /d /c start.cmd。</span>
          </div>
          <div className="field">
            <label htmlFor="cwd">工作目录</label>
            <div className="edit-path">
              <input id="cwd" value={cwd} onChange={(e) => setCwd(e.target.value)} placeholder="建议使用该服务所在目录" />
              <button type="button" className="btn" onClick={() => void pick("directory")}>选择目录</button>
            </div>
          </div>
          <div className="field">
            <div className="edit-head">
              <label htmlFor="env">环境变量</label>
              <span className="hint">每行一个 KEY=VALUE，明文保存</span>
              <span className="spacer" />
              <button type="button" className="link-btn" disabled={multiline || !/^[a-z]:[\\/]/i.test(cwd.trim())} onClick={setTemp}
                title="将 TEMP 和 TMP 设为工作目录下的 tmp，需要绝对路径">使用独立临时目录</button>
            </div>
            <textarea id="env" value={env} onChange={(e) => setEnv(e.target.value)} readOnly={multiline}
              placeholder={"PORT=6333\nLOG_LEVEL=info"} rows={3} />
            {multiline && <span className="hint">已有跨行变量值，请直接在 oxfile.toml 中修改变量。</span>}
          </div>
        </fieldset>
        </div>
        {error && <div className="error-box" role="alert"><code>{error}</code></div>}
        <div className="dialog-actions">
          <span className="muted">仅保存配置，下次启动或重启时生效。</span>
          <button type="button" className="btn" disabled={busy} onClick={onClose}>取消</button>
          <button type="submit" className="btn btn-primary" disabled={busy}>{busy ? "校验中…" : "保存配置"}</button>
        </div>
      </form>
    </div>
  );
}
