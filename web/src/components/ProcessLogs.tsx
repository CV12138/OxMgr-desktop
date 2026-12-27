import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { api } from "../api";
import { desktop, errorText } from "../desktop";
import { parseAnsi, stripAnsi } from "../ansi";
import { readStored, writeStored } from "../format";
import type { LogLine, ManagedProcess } from "../types";
import type { LiveState } from "../useLive";
import { SearchIcon } from "./Icons";

const MAX_LINES = 5000;
const FOLLOW_KEY = "oxmgr.logs.follow";
const TIMESTAMPS_KEY = "oxmgr.logs.timestamps";
const WRAP_KEY = "oxmgr.logs.wrap";
const PRETTY_KEY = "oxmgr.logs.prettyJson";

function readBool(key: string, fallback: boolean): boolean {
  const value = readStored(key);
  return value === null ? fallback : value === "true";
}

interface Props {
  process: ManagedProcess;
  followLogs: LiveState["followLogs"];
}

export function ProcessLogs({ process, followLogs }: Props) {
  const [stream, setStream] = useState<"stdout" | "stderr" | "both">("both");
  const [lines, setLines] = useState<LogLine[]>([]);
  const [filter, setFilter] = useState("");
  const [follow, setFollow] = useState(() => readBool(FOLLOW_KEY, true));
  const [timestamps, setTimestamps] = useState(() => readBool(TIMESTAMPS_KEY, true));
  const [wrap, setWrap] = useState(() => readBool(WRAP_KEY, true));
  const [prettyJson, setPrettyJson] = useState(() => readBool(PRETTY_KEY, false));
  const [jsonOverride, setJsonOverride] = useState<Record<string, boolean>>({});
  const [readError, setReadError] = useState("");
  const [loading, setLoading] = useState(true);
  const [exporting, setExporting] = useState(false);
  const [exportError, setExportError] = useState("");
  const [clearTarget, setClearTarget] = useState<ManagedProcess | null>(null);
  const [clearing, setClearing] = useState(false);
  const [clearResult, setClearResult] = useState("");
  const canClear = !process.pid && ["stopped", "crashed", "errored"].includes(process.status);
  const box = useRef<HTMLDivElement>(null);

  useEffect(() => {
    let cancelled = false;
    // Live lines that arrive before the file tail are held back: the tail is
    // read later on the server, so it may already contain some of them.
    let pending: LogLine[] | null = [];
    setLines([]);
    setLoading(true);
    setReadError("");

    const unsubscribe = followLogs(process.name, (line) => {
      if (stream !== "both" && line.stream !== stream) return;
      if (pending) {
        pending.push(line);
        if (pending.length > MAX_LINES) pending.shift();
      }
      else setLines((prev) => [...prev, line].slice(-MAX_LINES));
    });
    const unified = !!process.stdout_log && process.stdout_log === process.stderr_log;
    const sources: LogLine["stream"][] = stream !== "both" ? [stream] : unified ? ["stdout"] : ["stdout", "stderr"];
    void Promise.all(sources.map((source) => api
      .tail(process.name, source)
      .catch((err) => {
        if (!cancelled) setReadError("读取日志失败，" + (err instanceof Error ? err.message : String(err)));
        return [] as LogLine[];
      })))
      .then((tails) => {
        if (cancelled) return;
        const live = pending ?? [];
        pending = null;
        const tail = tails.flat();
        if (tail.every((line) => line.stamp)) {
          tail.sort((a, b) => a.stamp!.localeCompare(b.stamp!));
        }
        const skip = new Set<LogLine>();
        for (const [i, source] of sources.entries()) {
          const incoming = unified ? live : live.filter((line) => line.stream === source);
          for (const line of incoming.slice(0, overlap(tails[i] ?? [], incoming))) skip.add(line);
        }
        setLines([...tail, ...live.filter((line) => !skip.has(line))].slice(-MAX_LINES));
        setLoading(false);
      });

    return () => {
      cancelled = true;
      unsubscribe();
    };
  }, [process.name, process.stdout_log, process.stderr_log, stream, followLogs]);

  const visible = useMemo(() => {
    const needle = filter.trim().toLowerCase();
    // Match what is on screen, not the raw text with its colour codes.
    return needle ? lines.filter((line) => analyse(line).lower.includes(needle)) : lines;
  }, [lines, filter]);

  const rendered = useMemo(
    () => visible.map((line) => ({ line, json: analyse(line).json })),
    [visible],
  );

  const exportView = async () => {
    setExporting(true);
    setExportError("");
    try {
      const text = visible.map((line) => [line.stamp || line.time, process.stdout_log === process.stderr_log ? "combined" : line.stream, stripAnsi(line.text)].join("\t")).join("\r\n");
      if (new TextEncoder().encode(JSON.stringify(text)).length > 8000000) throw new Error("日志过大，请筛选后导出。");
      await desktop.exportLogs(text);
    } catch (err) {
      setExportError(errorText(err));
    } finally {
      setExporting(false);
    }
  };

  useEffect(() => {
    if (follow && box.current) box.current.scrollTop = box.current.scrollHeight;
  }, [visible, follow]);

  return (
    <div className="terminal">
      <div className="terminal-bar">
        <div className="segmented" role="group" aria-label="日志来源">
          {(["both", "stdout", "stderr"] as const).map((name) => (
            <button key={name} type="button" aria-pressed={stream === name} onClick={() => setStream(name)}>
              {name === "both" ? "合并" : name}
            </button>
          ))}
        </div>
        <label className="search">
          <SearchIcon />
          <span className="sr-only">筛选日志</span>
          <input value={filter} onChange={(e) => setFilter(e.target.value)} placeholder="筛选日志内容" className="mono" style={{ fontSize: 12 }} />
        </label>
        <Check label="跟随" checked={follow} storageKey={FOLLOW_KEY} onChange={setFollow} />
        <button type="button" className="btn btn-sm" title="只清空当前视图，保留磁盘日志"
          disabled={loading || lines.length === 0} onClick={() => setLines([])}>清屏</button>
        {desktop.management && <button type="button" className="btn btn-sm" title="导出当前筛选结果，可能包含敏感信息"
          disabled={loading || exporting || !visible.length} onClick={() => void exportView()}>导出当前日志</button>}
        {desktop.management && <button type="button" className="btn btn-sm" disabled={loading || clearing || !canClear}
          title={canClear ? "清空当前服务的默认输出文件" : "请先停止服务"}
          onClick={() => { setClearTarget(process); setClearResult(""); }}>清理磁盘日志</button>}
        <Check label="时间戳" checked={timestamps} storageKey={TIMESTAMPS_KEY} onChange={setTimestamps} />
        <Check label="自动换行" checked={wrap} storageKey={WRAP_KEY} onChange={setWrap} />
        <Check
          label="格式化 JSON"
          checked={prettyJson}
          storageKey={PRETTY_KEY}
          onChange={(value) => {
            setPrettyJson(value);
            setJsonOverride({});
          }}
        />
      </div>
      {clearTarget && <div className="terminal-bar" role="alert">
        <span>永久清空 {clearTarget.name} 的两个通道？包含未显示的行，保留轮转备份。此操作无法撤销。</span>
        <button type="button" className="btn btn-sm" disabled={clearing} onClick={() => setClearTarget(null)}>取消</button>
        <button type="button" className="btn btn-sm btn-danger" disabled={clearing || !canClear} onClick={async () => {
          setClearing(true);
          try {
            const result = await desktop.clearLogs(clearTarget);
            setLines([]);
            setClearResult("已清空 " + result.count + " 个日志文件。");
          } catch (err) { setClearResult(errorText(err)); }
          finally { setClearing(false); setClearTarget(null); }
        }}>确认清空</button>
      </div>}
      {clearResult && <div className="terminal-bar" role="status">{clearResult}</div>}
      <div className={`terminal-lines${wrap ? "" : " nowrap"}`} ref={box} role="log" aria-live="off">
        {readError && <div className="error-box"><code>{readError}</code></div>}
        {exportError && <div className="error-box" role="alert">{exportError}</div>}
        {rendered.map(({ line, json }) => {
          const pretty = jsonOverride[line.key] ?? prettyJson;
          return (
            <div key={line.key} className={`log-line ${line.stream}`}>
              {timestamps && <time>{line.time}</time>}
              {stream === "both" && <small className="log-source">{process.stdout_log === process.stderr_log ? "合并" : line.stream}</small>}
              <span>
                {json ? (
                  <button
                    type="button"
                    className="json-toggle"
                    aria-expanded={pretty}
                    title={pretty ? "折叠 JSON" : "展开 JSON"}
                    onClick={() => setJsonOverride((prev) => ({ ...prev, [line.key]: !pretty }))}
                  >
                    <JsonText value={json} pretty={pretty} />
                  </button>
                ) : (
                  <AnsiText text={line.text} />
                )}
              </span>
            </div>
          );
        })}
        {!readError && !loading && visible.length === 0 && (
          <div className="log-line">
            <span className="muted">{filter ? "没有匹配的日志。" : stream === "both" ? "暂无日志输出。" : `暂无 ${stream} 输出。`}</span>
          </div>
        )}
      </div>
    </div>
  );
}

function Check({
  label,
  checked,
  storageKey,
  onChange,
}: {
  label: string;
  checked: boolean;
  storageKey: string;
  onChange: (value: boolean) => void;
}) {
  return (
    <label className="check">
      <input
        type="checkbox"
        checked={checked}
        onChange={(e) => {
          onChange(e.target.checked);
          writeStored(storageKey, String(e.target.checked));
        }}
      />
      {label}
    </label>
  );
}

type Analysis = { lower: string; json: object | null };

// Each line is analysed once: a new line used to re-run ANSI stripping and
// JSON.parse over all 5000 kept lines. Lines are immutable objects, so the
// cache entry goes away together with the line.
const analysed = new WeakMap<LogLine, Analysis>();

function analyse(line: LogLine): Analysis {
  let result = analysed.get(line);
  if (!result) {
    const plain = stripAnsi(line.text);
    result = { lower: plain.toLowerCase(), json: tryParseJson(plain) };
    analysed.set(line, result);
  }
  return result;
}

/** Returns objects/arrays only, so plain text and JSON scalars keep their ANSI styling. */
function tryParseJson(plainText: string): object | null {
  const plain = plainText.trim();
  if (!plain.startsWith("{") && !plain.startsWith("[")) return null;
  try {
    const value: unknown = JSON.parse(plain);
    return typeof value === "object" && value !== null ? value : null;
  } catch {
    return null;
  }
}

function JsonText({ value, pretty }: { value: object; pretty: boolean }) {
  const source = pretty ? JSON.stringify(value, null, 2) : JSON.stringify(value);
  const token = /("(?:\\.|[^"\\])*")(\s*:)?|\b(true|false|null)\b|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/g;
  const parts: ReactNode[] = [];
  let last = 0;
  let key = 0;
  let match: RegExpExecArray | null;

  while ((match = token.exec(source)) !== null) {
    if (match.index > last) {
      parts.push(<span key={key++} className="json-punct">{source.slice(last, match.index)}</span>);
    }
    if (match[2]) {
      parts.push(<span key={key++} className="json-key">{match[1]}</span>);
      parts.push(<span key={key++} className="json-punct">{match[2]}</span>);
    } else if (match[1]) {
      parts.push(<span key={key++} className="json-string">{match[1]}</span>);
    } else if (match[3]) {
      parts.push(<span key={key++} className="json-literal">{match[3]}</span>);
    } else if (match[4]) {
      parts.push(<span key={key++} className="json-number">{match[4]}</span>);
    }
    last = token.lastIndex;
  }
  if (last < source.length) {
    parts.push(<span key={key++} className="json-punct">{source.slice(last)}</span>);
  }
  return <>{parts}</>;
}

function AnsiText({ text }: { text: string }) {
  const segments = parseAnsi(text);
  const first = segments[0];
  if (segments.length === 1 && first && !first.style.fg && !first.style.bg && !first.style.bold) {
    return <>{text}</>;
  }
  return (
    <>
      {segments.map((seg, i) => {
        const s = seg.style;
        if (!s.fg && !s.bg && !s.bold) return <span key={i}>{seg.text}</span>;
        return (
          <span key={i} style={{ color: s.fg, backgroundColor: s.bg, fontWeight: s.bold ? 700 : undefined }}>
            {seg.text}
          </span>
        );
      })}
    </>
  );
}

/** Number of leading `live` lines already present at the end of `tail`. */
function overlap(tail: LogLine[], live: LogLine[]): number {
  for (let size = Math.min(tail.length, live.length); size > 0; size -= 1) {
    const start = tail.length - size;
    if (live.slice(0, size).every((line, index) => line.text === tail[start + index]?.text)) {
      return size;
    }
  }
  return 0;
}
