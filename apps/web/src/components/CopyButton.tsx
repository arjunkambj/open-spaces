import { useEffect, useState } from "react";
import { copy } from "../content";

/**
 * Copies a line to the clipboard. It needs the page's script, so it only shows once that has
 * run: without it, the line can still be selected and copied by hand.
 */
export function CopyButton({ text }: { text: string }) {
  const [ready, setReady] = useState(false);
  const [copied, setCopied] = useState(false);
  useEffect(() => setReady(true), []);
  useEffect(() => {
    if (!copied) return;
    const timer = setTimeout(() => setCopied(false), 1800);
    return () => clearTimeout(timer);
  }, [copied]);

  if (!ready) return null;
  return (
    <button
      type="button"
      onClick={() => navigator.clipboard.writeText(text).then(() => setCopied(true))}
      className="shrink-0 rounded-full bg-white/15 px-3.5 py-1 font-sans text-xs font-semibold text-white transition-colors duration-150 hover:bg-white/25"
    >
      <span aria-live="polite">{copied ? copy.done : copy.button}</span>
    </button>
  );
}
