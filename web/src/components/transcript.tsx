import { memo, useState, type KeyboardEvent, type MouseEvent } from "react";
import { AnimatePresence, motion } from "motion/react";
import { CheckIcon, CopyIcon, DownloadIcon, PauseIcon, PlayIcon, ShareIcon, Trash2Icon } from "lucide-react";
import { Button } from "@/components/ui/button";
import { BREAK, clearAll, copyText, gap, hasWords, plain, playFrom, saveText, saveWav, shareText, togglePlay, useApp, wordsOf, type Session } from "@/lib/app";
import { dirOf, engine, htmlLang, type Word } from "@/lib/engine";

export function Transcript() {
  const sessions = useApp(s => s.sessions);
  return (
    <section aria-label="Transcript" className="mx-auto w-full max-w-3xl px-5 pb-10 sm:px-9">
      <Tools />
      <AnimatePresence initial={false}>
        {sessions.map(s => (
          <motion.div key={s.id} initial={{ opacity: 0, y: 24 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, transition: { duration: 0.15 } }} transition={{ type: "spring", stiffness: 260, damping: 28 }}>
            <SessionView s={s} />
          </motion.div>
        ))}
      </AnimatePresence>
    </section>
  );
}

function Tools() {
  const some = useApp(s => s.sessions.some(x => hasWords(x))), any = useApp(s => s.sessions.some(x => !x.live)), idle = useApp(s => s.mode === "idle");
  const [copied, setCopied] = useState(false);
  const quiet = "text-muted-foreground hover:text-accent-foreground max-[26rem]:px-2.5";
  if (!some && !any) return <div className="h-4" />;
  return (
    <div role="group" aria-label="Transcript actions" id="tools" className="sticky top-0 z-10 -mx-3.5 flex bg-background py-1.5 max-[26rem]:-mx-2.5">
      {some && <>
      <Button id="copy" variant="ghost" className={quiet} onClick={async () => { if (await copyText()) { setCopied(true); setTimeout(() => setCopied(false), 1600); } }}>
        <span className="relative grid size-4 place-items-center *:absolute max-[26rem]:hidden">
          <AnimatePresence initial={false}>
            <motion.span key={String(copied)} initial={{ scale: 0.4, opacity: 0 }} animate={{ scale: 1, opacity: 1 }} exit={{ scale: 0.4, opacity: 0 }} transition={{ type: "spring", stiffness: 500, damping: 28 }}>
              {copied ? <CheckIcon className="text-string" /> : <CopyIcon />}
            </motion.span>
          </AnimatePresence>
        </span>
        <span aria-live="polite">{copied ? "Copied" : "Copy"}</span>
      </Button>
      {"share" in navigator && <Button id="share" variant="ghost" className={quiet} onClick={shareText}><ShareIcon className="max-[26rem]:hidden" />Share</Button>}
      <Button id="save-txt" variant="ghost" className={quiet} onClick={saveText}><DownloadIcon className="max-[26rem]:hidden" />Save text</Button>
      </>}
      <Button id="clear" variant="ghost" className={`${quiet} ms-auto`} disabled={!idle} onClick={() => { clearAll(); document.getElementById("main")!.focus(); }}><Trash2Icon className="max-[26rem]:hidden" />Clear</Button>
    </div>
  );
}

function when(at: number) {
  const d = new Date(at), time = d.toLocaleTimeString("en", { timeStyle: "short" });
  return d.toDateString() === new Date().toDateString() ? `Today, ${time}` : `${d.toLocaleDateString("en", { month: "short", day: "numeric", year: "numeric" })}, ${time}`;
}

const SessionView = memo(function SessionView({ s }: { s: Session }) {
  const playing = useApp(x => x.playing === s.id), dir = dirOf(s.lang), last = s.batches.at(-1)?.at(-1);
  let base = 0;
  return (
    <article className="session py-5" data-session={s.id}>
      <header dir={dir === "auto" ? "ltr" : dir} className="mb-1.5 flex min-h-11 flex-wrap items-center gap-x-3">
        <p dir="ltr" className="meta min-w-0 text-[0.9375rem] text-muted-foreground tabular-nums">
          {s.lang && <bdi lang={htmlLang(s.lang)} dir={dir} className="mr-2 font-semibold text-foreground">{engine.langName(s.lang)}</bdi>}
          {s.title && <bdi className="mr-2 font-medium text-foreground">{s.title}</bdi>}
          <span className="whitespace-nowrap">{when(s.at)}</span>
        </p>
        <div dir="ltr" className="ms-auto -me-3.5 max-[26rem]:-me-2.5 flex text-muted-foreground empty:hidden">
          {s.url && !s.live && <Button variant="ghost" className="gap-1.5 max-[26rem]:px-2.5" onClick={() => togglePlay(s)}>{playing ? <PauseIcon /> : <PlayIcon />}{playing ? "Pause" : "Play"}</Button>}
          {s.wav && <Button variant="ghost" className="gap-1.5 max-[26rem]:px-2.5" onClick={() => saveWav(s)}><DownloadIcon /><span><span className="max-[26rem]:sr-only">Save </span>WAV</span></Button>}
        </div>
      </header>
      <p className="words" lang={s.lang ? htmlLang(s.lang) : undefined} dir={dir} onClick={tap} onKeyDown={keys(s)}>
        {s.batches.map((b, i) => { const at = base; base += b.length; return <Batch key={i} words={b} prev={s.batches[i - 1]?.at(-1)} base={at} heard={!!s.url && !s.live} settle={!s.live ? "" : s.title ? "settle" : "settle settle-voice"} />; })}
        {s.live && <>
          {s.open.length > 0 && <>{gap(last, s.open[0])}<span className="open text-muted-foreground">{plain(s.open)}</span></>}
          {s.tail.length > 0 && <>{gap(s.open.at(-1) || last, s.tail[0])}<span className="tail text-muted-foreground underline decoration-dotted decoration-1 underline-offset-[0.35em]">{plain(s.tail)}</span></>}
          <span className="caret" aria-hidden="true" />
        </>}
        {!s.live && !hasWords(s) && <span lang="en" className="text-lg text-muted-foreground">No speech recognized.</span>}
      </p>
    </article>
  );
  function tap(ev: MouseEvent) {
    const w = (ev.target as Element).closest<HTMLElement>(".w");
    if (w && getSelection()?.isCollapsed !== false) hear(s, w);  // selecting text is not a tap
  }
});
const hear = (s: Session, w: HTMLElement) => playFrom(s, wordsOf(s)[+w.dataset.i!].start);

const Batch = memo(function Batch({ words, prev, base, heard, settle }: { words: Word[]; prev?: Word; base: number; heard: boolean; settle: string }) {
  if (!heard) return <span className={settle || undefined}>{gap(prev, words[0]) + plain(words)}</span>;
  return words.map((w, i) => {
    const space = gap(i ? words[i - 1] : prev, w), n = base + i;
    if (BREAK.test(w.text)) return space + w.text;
    return <span key={n}>{space}<span className="w" data-i={n} {...(n === 0 ? { tabIndex: 0, role: "button" } : {})}>{w.text}</span></span>;
  });
});

/** One word is in the tab order; arrows move along the line, Enter plays from there. */
const keys = (s: Session) => (ev: KeyboardEvent) => {
  const w = (ev.target as Element).closest<HTMLElement>(".w");
  if (!w) return;
  if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); return hear(s, w); }
  const rtl = getComputedStyle(w).direction === "rtl";
  const step = ev.key === "ArrowRight" ? (rtl ? -1 : 1) : ev.key === "ArrowLeft" ? (rtl ? 1 : -1) : 0;
  if (!step) return;
  const all = [...ev.currentTarget.querySelectorAll<HTMLElement>(".w")], to = all[all.indexOf(w) + step];
  if (!to) return;
  ev.preventDefault();
  for (const a of ["tabindex", "role"]) { to.setAttribute(a, w.getAttribute(a)!); w.removeAttribute(a); }
  to.focus();
};
