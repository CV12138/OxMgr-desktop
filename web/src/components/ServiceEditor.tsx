import { useRef, useState, type FormEvent } from "react";
import { desktop, errorText, stopMethod, type ConfigSnapshot, type ServiceConfig } from "../desktop";
import { useModal } from "../useModal";
import { CloseIcon } from "./Icons";
import { FieldLabel } from "./FieldLabel";
import { forceWarning, interruptWarning, stopLabels } from "../format";
import type { StopMethod } from "../types";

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
  const [method, setMethod] = useState<StopMethod>(() => stopMethod(initial));
  const [force, setForce] = useState(initial?.allow_force_kill ?? false);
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
  const [advanced, setAdvanced] = useState(false);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [copying, setCopying] = useState(false);
  const [removing, setRemoving] = useState(false);
  const locked = registered && !copying;
  const redis = method === "redis";
  const automation = [
    schedule.trim() && "定时任务",
    cron.trim() && "定时重启",
    health.trim() && "健康检查",
    limit && limit !== "10" && "重启上限",
  ].filter(Boolean);
  const cronHelp = "使用 UTC 五段（分 时 日 月 周）或六段（秒在首位），管理器完全退出后需手动启用。";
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
      if (desktop.management && method === "custom" && !stopCommand.trim()) throw new Error("请输入停止命令或选择其他停机方式。");
      if (desktop.management && redis && !args.trim()) throw new Error("Redis 原生停机需要在启动参数中指定配置文件。");
      if (desktop.management && schedule.trim() && (cron.trim() || health.trim())) setAdvanced(true);
      if (desktop.management && schedule.trim() && cron.trim()) throw new Error("定时任务和定时重启只能填写一项。");
      if (desktop.management && schedule.trim() && health.trim()) throw new Error("定时任务按退出码记录结果，不能配置持续健康检查。");
      const config = await desktop.save(revision, copying ? "" : initial?.name ?? "", {
        name: name.trim(), program: program.trim(), cwd: cwd.trim(), args: args.trim(),
        ...(desktop.management ? {
          namespace: group.trim(),
          start_order: order === "" ? null : Number(order),
          stop_timeout_secs: stopTimeout === "" ? null : Number(stopTimeout),
          stop_method: method,
          allow_force_kill: force,
          desktop_stop_command: method === "custom" ? stopCommand.trim() : "",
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
            {copying && <div className="safety-note">仅复制表单字段。请核对端口、数据目录和停机目标，避免影响原服务。</div>}
            <div className="edit-identity">
              <div className="field">
                <FieldLabel field="name" help={locked ? "服务运行中，停止后可改名。" : "可用英文字母、数字、短横线和下划线。不要以短横线开头，不能使用 all 或纯数字。"}>服务名称</FieldLabel>
                <input id="name" ref={nameField} value={name} onChange={e => setName(e.target.value)}
                  required readOnly={locked} placeholder={redis ? "redis-local" : "api-local"} />
              </div>
              {desktop.management && <>
                <div className="field">
                  <label htmlFor="namespace">服务分组</label>
                  <input id="namespace" value={group} onChange={e => setGroup(e.target.value)} placeholder={redis ? "存储" : "开发工具"} />
                </div>
                <div className="field">
                  <FieldLabel field="start-order" help="数字越小越靠前，留空按文件顺序排列。">列表顺序</FieldLabel>
                  <input id="start-order" type="number" min="-2147483648" max="2147483647" step="1"
                    value={order} onChange={e => setOrder(e.target.value)} placeholder="10" />
                </div>
              </>}
            </div>
            <div className="field">
              <FieldLabel field="program" help={"填写不带引号的 EXE 路径。相对路径从管理器目录开始，也可用 " + base + "/tools/app.exe。脚本需指定解释器。"}>程序路径</FieldLabel>
              <div className="edit-path">
                <input id="program" ref={programField} value={program} required placeholder={redis ? "./services/redis/redis-server.exe" : "./services/api/server.exe"}
                  onChange={e => setProgram(e.target.value)} />
                <button type="button" className="btn" onClick={() => void pick("program")}>选择程序</button>
              </div>
            </div>
            <div className="field">
              <FieldLabel field="cwd" help="建议选择服务所在目录。相对工作目录从管理器目录开始，服务通常从工作目录解析参数中的相对路径。">工作目录</FieldLabel>
              <div className="edit-path">
                <input id="cwd" value={cwd} onChange={e => setCwd(e.target.value)} placeholder={redis ? "./services/redis" : "./services/api"} />
                <button type="button" className="btn" onClick={() => void pick("directory")}>选择目录</button>
              </div>
            </div>
            <div className="edit-arguments">
              <div className="field">
                <FieldLabel field="args" help="路径用 /，含空格时加引号。脚本可用 powershell.exe 配合 -NoProfile -File 'D:/work/start.ps1'，或 cmd.exe 配合 /d /c start.cmd。">启动参数</FieldLabel>
                <input id="args" value={args} onChange={e => setArgs(e.target.value)} placeholder={redis ? "redis.windows.conf" : "--port 8080"} />
              </div>
              {desktop.management && <div className="field">
                <FieldLabel field="port" help="可选，仅填由主进程直接监听的本机端口。用于检查占用、常驻服务就绪和停机时的归属。Redis 可从配置文件读取，手填时需与文件一致。">本机 TCP 端口</FieldLabel>
                <input id="port" type="number" min="1" max="65535" step="1" value={port}
                  onChange={e => setPort(e.target.value)} placeholder={redis ? "6379" : "8080"} />
              </div>}
            </div>
            <div className="field">
              <div className="edit-head">
                <FieldLabel field="env" help="每行一个 KEY=VALUE。环境变量以明文保存在配置中，请勿填写密码。独立临时目录将 TEMP、TMP 设为工作目录下的 tmp。">环境变量（明文）</FieldLabel>
                <span className="spacer" />
                <button type="button" className="link-btn" disabled={multiline || (!portable && !/^[a-z]:[\\/]/i.test(cwd.trim()))} onClick={setTemp}>使用独立临时目录</button>
              </div>
              <textarea id="env" value={env} onChange={e => setEnv(e.target.value)} readOnly={multiline}
                placeholder={"LOG_LEVEL=info\nAPP_ENV=development"} rows={2} />
              {multiline && <div className="safety-note">有跨行变量值，请直接在 oxfile.toml 中修改。</div>}
            </div>
            <div className="edit-lifecycle">
              <div className="field">
                <FieldLabel field="policy" help="决定进程自行退出后是否重启。手动停止优先，定时任务等待下次计划。健康检查连续失败仍可触发重启。">重启策略</FieldLabel>
                <select id="policy" value={policy} onChange={e => setPolicy(e.target.value as ServiceConfig["restart_policy"])}>
                  <option value="never">退出后不自动重启</option>
                  <option value="on_failure">仅失败时重启</option>
                  <option value="always">总是重启</option>
                </select>
              </div>
              {desktop.management && <>
                <div className="field">
                  <FieldLabel field="stop-method" help="通用停机尝试关闭程序窗口或向独享控制台发送 Ctrl+C。Redis 使用原生保存停机，不需要脚本。自定义命令需自行核对目标。">停机方式</FieldLabel>
                  <select id="stop-method" value={method} onChange={e => setMethod(e.target.value as StopMethod)}>
                    <option value="generic">{stopLabels.generic}</option>
                    <option value="redis">{stopLabels.redis}</option>
                    <option value="custom">{stopLabels.custom}</option>
                  </select>
                </div>
                <div className="field">
                  <FieldLabel field="stop-timeout" help="可填 1 至 60 秒，包含停机请求和等待进程退出的时间。留空继承默认值，未设时为 5 秒。">停止等待（秒）</FieldLabel>
                  <input id="stop-timeout" type="number" min="1" max="60" step="1"
                    value={stopTimeout} onChange={e => setStopTimeout(e.target.value)} placeholder="5" />
                </div>
              </>}
            </div>
            {desktop.management && <>
              {method === "custom" && <div className="field">
                <FieldLabel field="stop-command" help="使用带目录的 EXE 路径。脚本需指定解释器。可读取 OXMGR_SERVICE_PID，设置端口后另有 OXMGR_SERVICE_PORT。目标不明时请让工具返回 78 以禁止强制结束。不要把密码放在命令中。">自定义停止命令</FieldLabel>
                <input id="stop-command" value={stopCommand} onChange={e => setStopCommand(e.target.value)}
                  placeholder="./tools/stop.exe --pid ${OXMGR_SERVICE_PID}" />
              </div>}
              <div className="edit-force">
                <div className="field">
                  <input id="allow-force-kill" type="checkbox" role="switch" checked={force} aria-describedby="stop-warning"
                    onChange={e => setForce(e.target.checked)} />
                  <FieldLabel field="allow-force-kill" help="默认关闭。开启后，手动或自动停机失败时可强制结束已核实的进程，未保存的数据可能丢失。身份核验失败时禁止强制结束。">允许强制结束进程</FieldLabel>
                </div>
                <div id="stop-warning" className="safety-note" role="status">
                  {force && <div>{forceWarning}</div>}
                  {method === "generic" && interruptWarning}
                  {redis && "启动参数只填一个配置文件，需设置 bind 127.0.0.1。停机前会保存数据。"}
                  {method === "custom" && (force ? "请核对命令目标。工具无法核实实例时应返回 78，否则可能触发强制结束。" : "请核对命令指向当前实例，避免停止其他服务。")}
                  {!copying && initial?.desktop_stop_command && method !== "custom" && "保存后将移除原自定义停止命令。"}
                </div>
              </div>
              <details className="automation" open={advanced} onToggle={e => setAdvanced(e.currentTarget.open)}
                onInvalidCapture={() => setAdvanced(true)}>
                <summary>定时任务、定时重启与持续健康检测
                  {automation.length > 0 && !advanced && <span>已配置 {automation.join(" · ")}</span>}
                </summary>
                <div className="edit-pair">
                  <div className="field">
                    <FieldLabel field="schedule" help={"留空为常驻服务。启用后等到计划时间执行，上一轮未结束时跳过。" + cronHelp}>定时任务（UTC）</FieldLabel>
                    <input id="schedule" value={schedule} onChange={e => setSchedule(e.target.value)} placeholder="0 3 * * *" />
                  </div>
                  <div className="field">
                    <FieldLabel field="cron-restart" help={"仅对运行中的常驻服务生效，按当前实例的停机配置执行。" + cronHelp}>定时重启（UTC）</FieldLabel>
                    <input id="cron-restart" value={cron} onChange={e => setCron(e.target.value)} placeholder="0 4 * * *" />
                  </div>
                </div>
                <div className="field">
                  <FieldLabel field="health-command" help="仅用于常驻服务。退出码 0 表示健康，非零或超时计为失败。检查命令应只读且能自行退出。留空时不单独配置。">持续健康检查命令</FieldLabel>
                  <input id="health-command" value={health} onChange={e => setHealth(e.target.value)}
                    placeholder="./tools/check.exe --local" />
                </div>
                <div className="health-fields">
                  <div className="field">
                    <FieldLabel field="health-interval" help="上一次检测完成到下一次启动的间隔，默认 30 秒。">间隔（秒）</FieldLabel>
                    <input id="health-interval" type="number" min="1" max="4294967295" step="1" placeholder="30" disabled={!health.trim()}
                      value={interval} onChange={e => setIntervalSeconds(e.target.value)} />
                  </div>
                  <div className="field">
                    <FieldLabel field="health-timeout" help="单次检查超过此时间记为失败，默认 5 秒。">超时（秒）</FieldLabel>
                    <input id="health-timeout" type="number" min="1" max="4294967295" step="1" placeholder="5" disabled={!health.trim()}
                      value={timeout} onChange={e => setTimeoutSeconds(e.target.value)} />
                  </div>
                  <div className="field">
                    <FieldLabel field="health-failures" help="默认连续失败 3 次触发恢复。检测成功后重新计数。">连续失败次数</FieldLabel>
                    <input id="health-failures" type="number" min="1" max="4294967295" step="1" placeholder="3" disabled={!health.trim()}
                      value={failures} onChange={e => setFailures(e.target.value)} />
                  </div>
                  <div className="field">
                    <FieldLabel field="max-restarts" help="默认 10 次。手动重启后重新计数。达到上限仍连续检测失败时会尝试停机，停机失败后需手动处理。">重启上限</FieldLabel>
                    <input id="max-restarts" type="number" min="0" max="4294967295" step="1" placeholder="10"
                      value={limit} onChange={e => setLimit(e.target.value)} />
                  </div>
                </div>
                {health.trim() && <div className="safety-note">连续失败会触发重启，即使退出策略为不自动重启。达到上限后将尝试停机。</div>}
              </details>
            </>}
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
          <span className="muted">{locked ? "当前实例沿用旧配置，手动重启或重排后生效。" : "保存配置不会自动启动服务。"}</span>
          <button type="button" className="btn" disabled={busy} onClick={onClose}>取消</button>
          <button type="submit" className="btn btn-primary" disabled={busy}>{busy ? "校验中…" : "保存配置"}</button>
        </div>}
      </form>
    </div>
  );
}
