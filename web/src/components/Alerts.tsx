import { useEffect, useRef, useState } from "react";
import { describeEvent, eventKey } from "../events";
import { readStored, relativeTime, writeStored } from "../format";
import type { BusEvent } from "../types";
import { BellIcon } from "./Icons";

const SEEN_KEY = "oxmgr.alerts.seen";

interface Props {
  /** All known events, newest first (saved history plus live). */
  events: BusEvent[];
  nowSecs: number;
  onOpen: (processName: string) => void;
}

export function Alerts({ events, nowSecs, onOpen }: Props) {
  const [open, setOpen] = useState(false);
  const [seen, setSeen] = useState(() => Number(readStored(SEEN_KEY)) || 0);
  const root = useRef<HTMLDivElement>(null);

  const alerts = events.filter((event) => describeEvent(event).alert).slice(0, 30);
  const unread = alerts.filter((event) => event.at > seen).length;

  // Close on outside click and Escape.
  useEffect(() => {
    if (!open) return;
    const onPointer = (event: PointerEvent) => {
      if (!root.current?.contains(event.target as Node)) setOpen(false);
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    document.addEventListener("pointerdown", onPointer);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("pointerdown", onPointer);
      document.removeEventListener("keydown", onKey);
    };
  }, [open]);

  const markRead = () => {
    const latest = alerts[0]?.at ?? Math.floor(Date.now() / 1000);
    setSeen(latest);
    writeStored(SEEN_KEY, String(latest));
  };

  return (
    <div className="alerts" ref={root}>
      <button
        type="button"
        className={`icon-btn bell${unread ? " has-unread" : ""}`}
        aria-label={unread ? `告警，${unread} 条未读` : "告警"}
        aria-expanded={open}
        aria-haspopup="dialog"
        onClick={() => setOpen((value) => !value)}
      >
        <BellIcon />
        {unread > 0 && <span className="bell-count">{unread > 9 ? "9+" : unread}</span>}
      </button>

      {open && (
        <div className="alerts-panel" role="dialog" aria-label="告警">
          <div className="alerts-head">
            <h2>告警</h2>
            <button type="button" className="link-btn" disabled={unread === 0} onClick={markRead}>
              全部标为已读
            </button>
          </div>

          {alerts.length === 0 ? (
            <p className="alerts-empty">
              没有异常退出或失败任务。
            </p>
          ) : (
            <ul className="alerts-list">
              {alerts.map((event) => {
                const view = describeEvent(event);
                const name = event.process?.name ?? "管理器";
                return (
                  <li key={eventKey(event)}>
                    <button
                      type="button"
                      className={`alert-item ${view.tone}${event.at > seen ? " unread" : ""}`}
                      onClick={() => {
                        setOpen(false);
                        if (event.process?.name) onOpen(event.process.name);
                      }}
                    >
                      <span className="alert-dot" aria-hidden="true" />
                      <span className="alert-text">
                        <strong>
                          {name} <span>{view.label}</span>
                        </strong>
                        {view.detail && <small>{view.detail}</small>}
                      </span>
                      <time dateTime={new Date(event.at * 1000).toISOString()}>{relativeTime(event.at, nowSecs)}</time>
                    </button>
                  </li>
                );
              })}
            </ul>
          )}

        </div>
      )}
    </div>
  );
}
