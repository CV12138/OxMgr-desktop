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
  const [group, setGroup] = useState(initial?.namespace ?? "");
  const [order, setOrder] = useState(initial?.start_order?.toString() ?? "");
  const [stopTimeout, setStopTimeout] = useState(initial?.stop_timeout_secs?.toString() ?? "");
  const [stopCommand, setStopCommand] = useState(initial?.desktop_stop_command ?? "");
  const [port, setPort] = useState(initial?.desktop_port?.toString() ?? "");
  const [schedule, setSchedule] = useState(initial?.schedule ?? "");
  const [cron, setCron] = useState(initial?.cron_restart ?? "");
  const [health, setHealth] = useState(initial?.health_cmd ?? "");
  const [interval, setIntervalSeconds] = useState(initial?.health_interval_secs?.toString() ?? "");
  const [timeout, setTimeoutSeconds] = useState(initial?.health_timeout_secs?.toString() ?? "");
  const [failures, setFailures] = useState(initial?.health_max_failures?.toString() ?? "");
  const [limit, setLimit] = useState(initial?.max_restarts?.toString() ?? "");
  const [policy, setPolicy] = useState<ServiceConfig["restart_policy"]>(initial?.restart_policy ?? "never");
  const [env, setEnv] = useState(() => envText(initial?.env ?? {}));
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [copying, setCopying] = useState(false);
  const [removing, setRemoving] = useState(false);
  const locked = registered && !copying;
  const base = "${OXMGR_DESKTOP_DIR}";
  const portable = desktop.management && cwd.trim().length > 0 && (
    cwd.trim() === base || cwd.trim().startsWith(base + "/") || cwd.trim().startsWith(base + "\\") ||
    !/^[\\/~$]|^[a-z]:/i.test(cwd.trim())
  );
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
      let path = cwd.trim().replace(/\\/g, "/").replace(/\/+$/, "");
      if (portable && path !== base && !path.startsWith(base + "/")) {
        path = base + "/" + path;
      }
      const directory = path + "/tmp";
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
    if (busy || removing) return;
    setBusy(true);
    setError("");
    try {
      if (desktop.management && schedule.trim() && cron.trim()) throw new Error("定时任务和定时重启只能填写一项。");
      if (desktop.management && schedule.trim() && health.trim()) throw new Error("定时任务按退出码记录结果，不能配置持续健康检查。");
      const config = await desktop.save(revision, copying ? "" : initial?.name ?? "", {
        name: name.trim(), program: program.trim(), cwd: cwd.trim(), args: args.trim(),
        ...(desktop.management ? {
          namespace: group.trim(),
          start_order: order === "" ? null : Number(order),
          stop_timeout_secs: stopTimeout === "" ? null : Number(stopTimeout),
          desktop_stop_command: stopCommand.trim(),
          desktop_port: port === "" ? null : Number(port),
          schedule: schedule.trim() || null,
          cron_restart: cron.trim() || null,
          health_cmd: health.trim() || null,
          health_interval_secs: health.trim() && interval ? Number(interval) : null,
          health_timeout_secs: health.trim() && timeout ? Number(timeout) : null,
          health_max_failures: health.trim() && failures ? Number(failures) : null,
          max_restarts: limit ? Number(limit) : null,
        } : {}),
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
          <h2 id="edit-title">{copying ? "复制服务" : initial ? "编辑服务" : "添加服务"}</h2>
          <code className="version">oxfile.toml</code>
          <span className="spacer" />
          <button className="icon-btn" type="button" aria-label="关闭" disabled={busy} onClick={onClose}><CloseIcon /></button>
        </div>
        <div className="edit-scroll">
        <fieldset className="edit-body" disabled={busy || removing}>
          {copying && <span className="hint">仅复制表单中的字段。请检查端口、数据目录和环境变量，避免与原服务共用数据。</span>}
          <div className="edit-pair">
            <div className="field">
              <label htmlFor="name">服务名称</label>
              <input id="name" ref={nameField} value={name} onChange={(e) => setName(e.target.value)}
                required readOnly={locked} placeholder="例如 qdrant" />
              <span className="hint">{locked ? (desktop.management ? "请先停止服务再改名" : "已在 OxMgr 登记，名称不可更改") : "英文字母、数字、短横线或下划线"}</span>
            </div>
            <div className="field">
              <label htmlFor="policy">重启策略</label>
              <select id="policy" value={policy} onChange={(e) => setPolicy(e.target.value as ServiceConfig["restart_policy"])}>
                <option value="never">退出后不自动重启</option>
                <option value="on_failure">仅失败时重启</option>
                <option value="always">总是重启</option>
              </select>
            </div>
          </div>
          {desktop.management && <div className="edit-pair">
            <div className="field">
              <label htmlFor="namespace">服务分组</label>
              <input id="namespace" value={group} onChange={(e) => setGroup(e.target.value)} placeholder="例如 存储" />
            </div>
            <div className="field">
              <label htmlFor="start-order">列表顺序</label>
              <input id="start-order" type="number" min="-2147483648" max="2147483647" step="1"
                value={order} onChange={(e) => setOrder(e.target.value)} placeholder="数字越小越靠前，留空按文件顺序" />
            </div>
          </div>}
          <div className="field">
            <label htmlFor="program">程序路径</label>
            <div className="edit-path">
              <input id="program" ref={programField} value={program} required placeholder="D:/services/qdrant/qdrant.exe"
                onChange={(e) => setProgram(e.target.value)} />
              <button type="button" className="btn" onClick={() => void pick("program")}>选择程序</button>
            </div>
            {desktop.management && <span className="hint">相对路径以管理器所在目录为准，也可以填写 {base}/tools/app.exe。</span>}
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
          {desktop.management && <>
            <div className="edit-pair">
              <div className="field">
                <label htmlFor="port">本机 TCP 端口</label>
                <input id="port" type="number" min="1" max="65535" step="1" value={port}
                  onChange={(e) => setPort(e.target.value)} placeholder="可选，例 6333" />
                <span className="hint">请填写由主进程直接监听的端口。启动检查占用，常驻服务检查就绪，停机前核对归属。</span>
              </div>
              <div className="field">
                <label htmlFor="stop-timeout">停止等待时间（秒）</label>
                <input id="stop-timeout" type="number" min="1" max="60" step="1"
                  value={stopTimeout} onChange={(e) => setStopTimeout(e.target.value)} placeholder="1 至 60，留空继承默认值" />
                <span className="hint">默认 5 秒，包含命令执行和进程退出。</span>
              </div>
            </div>
            <div className="field">
              <label htmlFor="stop-command">自定义停止命令</label>
              <input id="stop-command" value={stopCommand} onChange={(e) => setStopCommand(e.target.value)}
                placeholder="例如 ./tools/stop.exe --pid ${OXMGR_SERVICE_PID}" />
              <span className="hint">{stopCommand.trim() ? "请核对目标实例。命令接收 OXMGR_SERVICE_PID 和已核验的 OXMGR_SERVICE_PORT。不要写入密码。" : "留空后管理器无法停止运行中的程序，需要使用服务自身的工具正常停机。"}</span>
            </div>
          </>}
          {desktop.management && <details className="automation" open={!!(initial?.schedule || initial?.cron_restart || initial?.health_cmd)}>
            <summary>定时任务、重启与持续健康检测</summary>
            <div className="edit-pair">
              <div className="field">
                <label htmlFor="schedule">定时任务（UTC）</label>
                <input id="schedule" value={schedule} onChange={e => setSchedule(e.target.value)}
                  placeholder="例如 0 3 * * *" />
                <span className="hint">留空为常驻服务。启用后等到计划时间执行，上次未结束会跳过。</span>
              </div>
              <div className="field">
                <label htmlFor="cron-restart">定时重启（UTC）</label>
                <input id="cron-restart" value={cron} onChange={e => setCron(e.target.value)}
                  placeholder="例如 0 4 * * *" />
                <span className="hint">仅对运行中的常驻服务生效。请配置正确的停止命令。</span>
              </div>
            </div>
            <span className="hint">Cron 支持五段（分 时 日 月 周）或六段（秒在首位）。采用 UTC 时间，管理器退出后需重新启用。</span>
            <div className="field">
              <label htmlFor="health-command">持续健康检查命令</label>
              <input id="health-command" value={health} onChange={e => setHealth(e.target.value)}
                placeholder="例如 ./tools/check.exe --local" />
              <span className="hint">仅用于常驻服务。命令返回 0 表示健康，非零或超时计为失败。留空关闭检查。</span>
            </div>
            <div className="health-fields">
              <div className="field">
                <label htmlFor="health-interval">间隔（秒）</label>
                <input id="health-interval" type="number" min="1" max="4294967295" step="1" placeholder="30" disabled={!health.trim()}
                  value={interval} onChange={e => setIntervalSeconds(e.target.value)} />
              </div>
              <div className="field">
                <label htmlFor="health-timeout">超时（秒）</label>
                <input id="health-timeout" type="number" min="1" max="4294967295" step="1" placeholder="5" disabled={!health.trim()}
                  value={timeout} onChange={e => setTimeoutSeconds(e.target.value)} />
              </div>
              <div className="field">
                <label htmlFor="health-failures">连续失败次数</label>
                <input id="health-failures" type="number" min="1" max="4294967295" step="1" placeholder="3" disabled={!health.trim()}
                  value={failures} onChange={e => setFailures(e.target.value)} />
              </div>
              <div className="field">
                <label htmlFor="max-restarts">重启上限</label>
                <input id="max-restarts" type="number" min="0" max="4294967295" step="1" placeholder="10"
                  value={limit} onChange={e => setLimit(e.target.value)} />
              </div>
            </div>
            <span className="hint">达到连续失败次数会尝试重启，与退出策略无关。达到重启上限后将尝试停机。停机失败会暂停自动重启，需手动处理。</span>
          </details>}
          <div className="field">
            <div className="edit-head">
              <label htmlFor="env">环境变量</label>
              <span className="hint">每行一个 KEY=VALUE，明文保存</span>
              <span className="spacer" />
              <button type="button" className="link-btn" disabled={multiline || (!portable && !/^[a-z]:[\\/]/i.test(cwd.trim()))} onClick={setTemp}
                title="将 TEMP 和 TMP 设为工作目录下的 tmp">使用独立临时目录</button>
            </div>
            <textarea id="env" value={env} onChange={(e) => setEnv(e.target.value)} readOnly={multiline}
              placeholder={"PORT=6333\nLOG_LEVEL=info"} rows={3} />
            {multiline && <span className="hint">已有跨行变量值，请直接在 oxfile.toml 中修改变量。</span>}
          </div>
        </fieldset>
        </div>
        {error && <div className="error-box" role="alert"><code>{error}</code></div>}
        {removing && initial ? <div className="dialog-actions">
          <span className="muted">从列表移除 {initial.name}？保留程序、数据和日志。</span>
          <button type="button" className="btn" disabled={busy} onClick={() => setRemoving(false)}>返回</button>
          <button type="button" className="btn btn-danger" disabled={busy} onClick={async () => {
            setBusy(true);
            try { onSaved(await desktop.remove(revision, initial.name)); }
            catch (err) { setError(errorText(err)); setRemoving(false); }
            finally { setBusy(false); }
          }}>确认删除</button>
        </div> : <div className="dialog-actions">
          {initial && !copying && <>
            {desktop.management && <button type="button" className="btn btn-danger" disabled={busy || locked}
              title={locked ? "请先停止服务" : "移除登记，保留数据"} onClick={() => setRemoving(true)}>删除</button>}
            <button type="button" className="btn" disabled={busy} onClick={() => {
              setName(initial.name + "-copy");
              setCopying(true);
              setError("");
              requestAnimationFrame(() => nameField.current?.select());
            }}>复制配置</button>
          </>}
          <span className="muted">保存后，下次启动或重启时生效。</span>
          <button type="button" className="btn" disabled={busy} onClick={onClose}>取消</button>
          <button type="submit" className="btn btn-primary" disabled={busy}>{busy ? "校验中…" : "保存配置"}</button>
        </div>}
      </form>
    </div>
  );
}
