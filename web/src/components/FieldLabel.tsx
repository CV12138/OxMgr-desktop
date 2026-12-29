import { useId, useLayoutEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";

interface Props {
  field: string;
  children: string;
  help: string;
}

export function FieldLabel({ field, children, help }: Props) {
  const id = useId();
  const button = useRef<HTMLButtonElement>(null);
  const tip = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);

  useLayoutEffect(() => {
    const anchor = button.current;
    const bubble = tip.current;
    if (!open || !anchor || !bubble) return;
    const position = () => {
      const box = anchor.getBoundingClientRect();
      const scroll = anchor.closest(".edit-scroll")?.getBoundingClientRect();
      if (!box.width || (scroll && (box.bottom < scroll.top || box.top > scroll.bottom))) {
        setOpen(false);
        return;
      }
      const middle = box.left + box.width / 2;
      const left = Math.max(8, Math.min(middle - bubble.offsetWidth / 2, innerWidth - bubble.offsetWidth - 8));
      const above = box.top > bubble.offsetHeight + 8;
      const top = above ? box.top - bubble.offsetHeight : box.bottom;
      bubble.style.left = left + "px";
      bubble.style.top = Math.max(8, Math.min(top, innerHeight - bubble.offsetHeight - 8)) + "px";
    };
    const dismiss = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      event.stopPropagation();
      setOpen(false);
    };
    position();
    window.addEventListener("resize", position);
    window.addEventListener("scroll", position, true);
    window.addEventListener("keydown", dismiss, true);
    return () => {
      window.removeEventListener("resize", position);
      window.removeEventListener("scroll", position, true);
      window.removeEventListener("keydown", dismiss, true);
    };
  }, [open]);

  return <div className="field-label">
    <label htmlFor={field}>{children}</label>
    <span className="field-help" onMouseEnter={() => setOpen(true)} onMouseLeave={() => setOpen(false)}>
      <button type="button" ref={button} aria-label={children + "帮助"} aria-describedby={open ? id : undefined}
        onFocus={() => setOpen(true)} onBlur={() => setOpen(false)} onClick={() => setOpen(true)}>?</button>
      {open && createPortal(
        <div ref={tip} role="tooltip" id={id} className="field-tooltip"><div>{help}</div></div>,
        document.body,
      )}
    </span>
  </div>;
}
