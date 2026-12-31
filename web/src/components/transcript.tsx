import { Fragment, memo, useMemo, useState, type KeyboardEvent, type MouseEvent } from "react";
import { CheckIcon, CopyIcon, PauseIcon, PlayIcon, PlusIcon, ShareIcon } from "lucide-react";
import { More, Rename } from "@/components/history";
import { Button } from "@/components/ui/button";
import { BREAK, clock, copyText, gap, hasWords, length, nameOf, plain, playFrom, shareText, show, togglePlay, useApp, when, wordsOf, type Session } from "@/lib/app";
import { dirOf, htmlLang, langName, type Word } from "@/lib/engine";

export const Transcript = ({ s }: { s: Session }) => (
  <article aria-label={nameOf(s)} data-session={s.id} className="session mx-auto w-full max-w-3xl px-5 pb-10 sm:px-9">
    <Head s={s} />
    <Text s={s} />
  </article>
);

/** Stays at the top. On a phone the name scrolls away and the actions stay. */
function Head({ s }: { s: Session }) {
  const [editing, edit] = useState(false), [copied, setCopied] = useState(false), playing = useApp(x => x.playing === s.id), idle = useApp(x => x.mode === "idle");
  const some = hasWords(s);
  return (
    <header className="sticky -top-15 z-10 bg-background sm:top-0 sm:flex sm:items-center sm:gap-4 sm:py-2">
      <div className="h-15 min-w-0 flex-1 pt-2 sm:h-auto sm:pt-0">
        <h2 className="flex text-[1.0625rem] leading-7 font-semibold">
          {editing ? <Rename s={s} done={() => edit(false)} />
            : <button type="button" id="title" title="Rename" dir="auto" onClick={() => edit(true)} className="-my-2 min-w-0 cursor-text truncate rounded-md py-2 text-left outline-none focus-visible:ring-[3px] focus-visible:ring-ring">{nameOf(s)}</button>}
        </h2>
        <p className="meta flex gap-3 text-sm whitespace-nowrap text-muted-foreground tabular-nums">
          {s.lang && <bdi lang={htmlLang(s.lang)} className="truncate">{langName(s.lang)}</bdi>}
          <span>{when(s.at)}</span>
          {!s.live && s.seconds && <span>{length(s.seconds)}</span>}
        </p>
      </div>
      <div role="group" aria-label="Transcript actions" className="-mx-3 flex flex-wrap text-muted-foreground sm:mx-0 sm:-me-3">
        {idle && <Button id="new" variant="ghost" className="me-auto text-foreground" onClick={() => { show(null); document.getElementById("main")!.focus(); }}><PlusIcon />New</Button>}
        <span className="me-auto sm:hidden" />
        {s.url && !s.live && <Button id="play" variant="ghost" size="icon" aria-label={playing ? "Pause" : "Play"} onClick={() => togglePlay(s)}>{playing ? <PauseIcon className="size-5" /> : <PlayIcon className="size-5" />}</Button>}
        <Button id="copy" variant="ghost" size="icon" aria-label={copied ? "Copied" : "Copy text"} disabled={!some} onClick={async () => { if (await copyText(s)) { setCopied(true); setTimeout(() => setCopied(false), 1600); } }}>
          {copied ? <CheckIcon className="size-5 text-string" /> : <CopyIcon className="size-5" />}
        </Button>
        <span role="status" className="sr-only">{copied && "Copied"}</span>
        {"share" in navigator && <Button id="share" variant="ghost" size="icon" aria-label="Share text" disabled={!some} onClick={() => shareText(s)}><ShareIcon className="size-5" /></Button>}
        <More s={s} onRename={() => { scrollTo(0, 0); edit(true); }} />
      </div>
    </header>
  );
}

function Text({ s }: { s: Session }) {
  const dir = dirOf(s.lang), last = s.batches.at(-1)?.at(-1);
  const paused = useApp(x => x.mode === "paused" || x.mode === "resuming");
  const lines = useMemo(() => { const words = wordsOf(s); return s.pauses?.map(at => { const i = words.findIndex(w => w.start >= at); return { at, i: i < 0 ? words.length : i }; }) ?? []; }, [s.batches, s.pauses]);
  let base = 0;
  const count = s.batches.reduce((n, b) => n + b.length, 0);
  // after the last word; a pause that the recording ended in is no gap
  const after = s.live || count ? lines.filter(l => l.i === count && (s.live || l.at < (s.seconds ?? Infinity))) : [];
  return (
    <p className="words pt-3" lang={s.lang ? htmlLang(s.lang) : undefined} dir={dir} onClick={tap} onKeyDown={keys(s)}>
      {s.batches.map((b, i) => { const at = base; base += b.length; return <Batch key={i} words={b} prev={s.batches[i - 1]?.at(-1)} base={at} lines={lines.some(l => l.i >= at && l.i < base) ? lines : undefined} heard={!!s.url && !s.live} settle={s.live ? "settle" : undefined} />; })}
      {after.map(l => <Gap key={l.at} at={l.at} />)}
      {s.live && <>
        {s.open.length > 0 && <>{!after.length && gap(last, s.open[0])}<span className="open text-muted-foreground">{plain(s.open)}</span></>}
        {s.tail.length > 0 && <>{(s.open.length > 0 || !after.length) && gap(s.open.at(-1) || last, s.tail[0])}<span className="tail text-muted-foreground underline decoration-dotted decoration-1 underline-offset-[0.35em]">{plain(s.tail)}</span></>}
        {!paused && <span className="caret" aria-hidden="true" />}
      </>}
      {!s.live && !hasWords(s) && <span lang="en" className="text-lg text-muted-foreground">No speech recognized.</span>}
    </p>
  );
  function tap(ev: MouseEvent) {
    const w = (ev.target as Element).closest<HTMLElement>(".w");
    if (w && getSelection()?.isCollapsed !== false) hear(s, w);  // selecting text is not a tap
  }
}
const hear = (s: Session, w: HTMLElement) => playFrom(s, wordsOf(s)[+w.dataset.i!].start);

type Line = { at: number; i: number };  // i: the first word after it
/** Where the recording was paused. Not a word: it cannot be selected or copied with the text. */
const Gap = ({ at }: { at: number }) => <span lang="en" dir="ltr" className="gap my-3 flex items-center gap-3 font-sans text-sm font-normal text-muted-foreground tabular-nums select-none before:flex-1 before:border-t before:border-input/50 after:flex-1 after:border-t after:border-input/50">Paused at {clock(at)}</span>;

const Batch = memo(function Batch({ words, prev, base, lines, heard, settle }: { words: Word[]; prev?: Word; base: number; lines?: Line[]; heard: boolean; settle?: string }) {
  const gaps = (n: number) => lines?.filter(l => l.i === n).map(l => <Gap key={"gap" + l.at} at={l.at} />) ?? [];
  if (!heard) {
    const cuts = [...new Set([base, ...lines?.map(l => l.i).filter(i => i > base && i < base + words.length) ?? [], base + words.length])];
    return <span className={settle}>{cuts.slice(0, -1).map((from, k) => {
      const before = gaps(from), part = words.slice(from - base, cuts[k + 1] - base);
      return <Fragment key={from}>{before}{(before.length ? "" : gap(prev, part[0])) + plain(part)}</Fragment>;
    })}</span>;
  }
  return words.map((w, i) => {
    const n = base + i, before = gaps(n), space = before.length ? "" : gap(i ? words[i - 1] : prev, w);
    if (BREAK.test(w.text)) return before.length ? <Fragment key={n}>{before}{w.text}</Fragment> : space + w.text;
    return <span key={n}>{before}{space}<span className="w" data-i={n} {...(n === 0 ? { tabIndex: 0, role: "button" } : {})}>{w.text}</span></span>;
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
