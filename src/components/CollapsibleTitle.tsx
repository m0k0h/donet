"use client";

import { useLayoutEffect, useRef, useState } from "react";

// Título en una línea con «…» si no cabe. Si está cortado, al pulsarlo se ve entero
// y al volver a pulsarlo se corta otra vez.
export default function CollapsibleTitle({ text }: { text: string }) {
  const ref = useRef<HTMLSpanElement>(null);
  const [open, setOpen] = useState(false);
  const [cut, setCut] = useState(false);

  // Se mira si no cabe al montar y cada vez que cambia el ancho (girar el móvil, etc.).
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const check = () => !open && setCut(el.scrollWidth > el.clientWidth);
    check();
    const ro = new ResizeObserver(check);
    ro.observe(el);
    return () => ro.disconnect();
  }, [open, text]);

  const toggleable = open || cut;
  return (
    <span
      ref={ref}
      role={toggleable ? "button" : undefined}
      tabIndex={toggleable ? 0 : undefined}
      aria-expanded={toggleable ? open : undefined}
      title={cut && !open ? text : undefined}
      onClick={() => toggleable && setOpen((o) => !o)}
      onKeyDown={(e) => {
        if (toggleable && (e.key === "Enter" || e.key === " ")) {
          e.preventDefault();
          setOpen((o) => !o);
        }
      }}
      className={`block ${open ? "break-words" : "truncate"} ${toggleable ? "cursor-pointer" : ""}`}
    >
      {text}
    </span>
  );
}
