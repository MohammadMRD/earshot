import { useEffect, useRef, useState } from "react";
import { MotionConfig } from "motion/react";
import { ArrowDownIcon, HistoryIcon, SettingsIcon, XIcon } from "lucide-react";
import { Dock, LIFT } from "@/components/dock";
import { DeleteQuestion, History } from "@/components/history";
import { Mark } from "@/components/mark";
import { Settings } from "@/components/settings";
import { Transcript } from "@/components/transcript";
import { Button } from "@/components/ui/button";
import { Sheet } from "@/components/ui/sheet";
import { dismissNotice, dismissToast, flush, focusOpener, hasPack, needsIOSHint, openFile, openSession, openSheet, saveAll, useApp } from "@/lib/app";
import { htmlLang, nativeNames, type Pack } from "@/lib/engine";

export function App() {
  const phase = useApp(s => s.phase), ready = useApp(hasPack), session = useApp(openSession), sheet = useApp(s => s.sheet);
  const packs = useApp(s => s.packs), installs = useApp(s => s.installs), suggested = useApp(s => s.suggested);
  // a pack picked in the language list takes the suggestion's place
  const picked = Object.keys(installs).find(f => installs[f].ctrl) || suggested;
  const idle = useApp(s => s.mode === "idle"), waiting = useApp(s => s.shell === "pending");
  // while idle only: another tab may remove the last pack during a recording, which still needs its Stop
  const offer = phase === "ready" && !ready && idle ? packs.find(p => p.file === picked) || packs[0] : undefined;
  const lifted = !session, was = useRef(ready);
  useEffect(() => {  // the first pack just landed: the key is the next thing to press
    if (phase === "ready" && ready && !was.current && !document.querySelector("[role=dialog]")) document.getElementById("rec")?.focus({ preventScroll: true });
    if (phase === "ready") was.current = ready;
  }, [ready, phase]);
  return (
    <MotionConfig reducedMotion="user">
      <>
        <div className="flex min-h-dvh flex-col">
          <Header />
          <main id="main" tabIndex={-1} inert={waiting} className="relative flex flex-1 flex-col outline-none">
            <Unsaved />
            <NoticeBar />
            {phase !== "loading" && (session ? <Transcript key={session.id} s={session} /> : <Opening offer={offer} ready={ready} />)}
          </main>
          {phase === "ready" && <Dock pack={offer} lifted={lifted} />}
          {lifted && phase === "ready" && <div className="shrink-0 short:hidden" style={{ height: `${LIFT * 100}dvh` }} />}
        </div>
        {!sheet && <Toasts className={`fixed inset-x-4 z-30 ${lifted ? "bottom-[max(1rem,env(safe-area-inset-bottom))]" : "bottom-48"}`} />}
        <Drop />
        <Sheets />
        <DeleteQuestion />
        <Follow />
      </>
    </MotionConfig>
  );
}

function Header() {
  const shell = useApp(s => s.shell), ready = useApp(hasPack), phase = useApp(s => s.phase), mode = useApp(s => s.mode);
  const status = mode === "live" || mode === "pausing" ? "Recording" : mode === "paused" || mode === "resuming" ? "Paused" : phase === "loading" ? "Starting" : phase === "failed" ? "Could not start"
    : shell === "failed" ? "Needs a connection to open" : shell === "pending" ? "Saving for offline use" : ready ? "Ready for offline use" : "Needs a language";
  return (
    <header className="flex items-center justify-between gap-2 pt-[max(0.625rem,env(safe-area-inset-top))] pr-[max(0.5rem,env(safe-area-inset-right))] pl-[max(1.25rem,env(safe-area-inset-left))] sm:pt-4 sm:pr-5 sm:pl-7">
      <div className="flex min-w-0 items-center gap-3">
        <Mark className="h-7 shrink-0" />
        <div className="min-w-0">
          <h1 className="truncate text-lg leading-tight font-semibold tracking-tight">Earshot</h1>
          <p id="offline" role="status" className="truncate text-[0.8125rem] leading-tight text-muted-foreground">{status}</p>
        </div>
      </div>
      <nav aria-label="App" inert={shell === "pending"} className="flex text-muted-foreground *:max-sm:w-11 *:max-sm:px-0">
        <Button id="open-history" variant="ghost" onClick={() => openSheet("history")}><HistoryIcon className="size-5" /><span className="max-sm:sr-only">Transcripts</span></Button>
        <Button id="open-settings" variant="ghost" onClick={() => openSheet("general")}><SettingsIcon className="size-5" /><span className="max-sm:sr-only">Settings</span></Button>
      </nav>
    </header>
  );
}

/** The start screen: the language on offer, or an invitation to speak. */
function Opening({ offer, ready }: { offer?: Pack; ready: boolean }) {
  return (
    <div id={ready ? "empty" : "setup"} className="flex flex-1 flex-col items-center justify-end px-6 pb-6 text-center short:pb-2">
      {offer ? <Offer p={offer} /> : ready && <>
        <h2 className="text-[clamp(2.5rem,11vw,4.5rem)] leading-[1.05] font-semibold tracking-[-0.035em] text-balance short:text-3xl">Say something.</h2>
        <p className="mt-4 max-w-sm text-lg leading-relaxed text-pretty text-muted-foreground short:mt-1 short:max-w-none">Press Record and speak, or open an audio or video file.<span className="pointer-coarse:hidden"> You can drop one here too.</span></p>
      </>}
    </div>
  );
}
function Offer({ p }: { p: Pack }) {
  const names = nativeNames(p), size = names.length > 2 ? "text-[clamp(1.75rem,8vw,3.25rem)] leading-[1.25]" : "text-[clamp(3.5rem,19vw,8rem)] leading-[1.25]";
  return (
    <>
      <p className={`names font-bold tracking-[-0.03em] text-balance short:text-3xl ${size}`}>
        {names.map(({ name, code }, i) => <span key={code}>{i > 0 && ", "}<bdi lang={htmlLang(code)}>{name}</bdi></span>)}
      </p>
      <p className="sub mt-1 text-lg short:hidden text-muted-foreground">{p.name}</p>
      <h2 className="mt-7 max-w-xs text-lg leading-snug font-medium text-balance short:mt-2 short:max-w-none">Download a language once, then transcribe with no connection.</h2>
      <p className="mt-2 max-w-xs text-[0.9375rem] text-balance text-muted-foreground short:mt-0">Your audio never leaves this device.</p>
      {needsIOSHint && <p className="ios mt-5 max-w-sm text-[0.9375rem] text-pretty">On iPhone or iPad, first tap Share, then “Add to Home Screen”, and open Earshot from there. The installed app keeps its own copy of each language.</p>}
    </>
  );
}

/** Stays until the browser accepts the text; every later save tries again. */
function Unsaved() {
  const n = useApp(s => s.unsaved.length);
  if (!n) return null;
  return (
    <div className="mx-auto w-full max-w-3xl px-4 sm:px-7">
      <div id="unsaved" role="alert" className="mt-3 flex flex-wrap items-center gap-2 rounded-xl bg-primary/14 py-2 pr-2 pl-4">
        <p className="flex-1 basis-60 py-1 leading-snug">{n === 1 ? "One transcript" : `${n} transcripts`} could not be stored on this device and will be lost when you close this page.</p>
        <Button onClick={saveAll}>Save text</Button>
        <Button variant="ghost" onClick={() => flush()}>Try again</Button>
      </div>
    </div>
  );
}

/** In view also when a long text is scrolled to its end, or the list covers the page. */
function NoticeBar({ inList = false }) {
  const n = useApp(s => (s.sheet === "history") === inList ? s.notice : null);
  if (!n) return null;
  return (
    <div className="sticky top-0 z-20 mx-auto w-full max-w-3xl bg-background px-4 [[role=dialog]_&]:bg-card pt-[max(0.75rem,env(safe-area-inset-top))] pb-2 sm:px-7">
      <div key={n.id} role={n.bad ? "alert" : "status"} className={`notice flex flex-wrap items-center gap-x-2 gap-y-1 rounded-xl py-1.5 pr-1.5 pl-4 ${n.bad ? "bg-primary/14" : "bg-secondary"}`}>
        <p className="flex-1 basis-48 py-2 leading-snug">{n.text}</p>
        {n.action && <Button onClick={() => { dismissNotice(); n.run?.(); }}>{n.action}</Button>}
        <Button variant="ghost" size="icon" aria-label="Dismiss message" onClick={dismissNotice}><XIcon /></Button>
      </div>
    </div>
  );
}

function Toasts({ className }: { className: string }) {
  const t = useApp(s => s.toast);
  return (
    <div role="status" className={`pointer-events-none flex justify-center ${className}`}>
      {t && (
        <div key={t.id} className="toast pointer-events-auto flex min-h-12 animate-in items-center rounded-3xl bg-foreground pr-1.5 pl-5 text-background shadow-[0_12px_32px_-10px_rgb(0_30_26/0.55)] duration-150 fade-in-0 motion-reduce:animate-none">
          <span className={t.undo ? "pr-1" : "py-2 pr-3.5"}>{t.text}</span>
          {t.undo && <>
            <Button variant="ghost" className="font-semibold hover:bg-background/15 hover:text-background focus-visible:ring-background" onClick={t.undo}>Undo</Button>
            <Button variant="ghost" size="icon" className="hover:bg-background/15 hover:text-background focus-visible:ring-background" aria-label="Dismiss" onClick={dismissToast}><XIcon /></Button>
          </>}
        </div>
      )}
    </div>
  );
}

function Sheets() {
  const sheet = useApp(s => s.sheet), close = () => openSheet(null), page = useRef(sheet);
  if (sheet && sheet !== "history") page.current = sheet;  // keeps its page while it slides away
  return (
    <>
      <Sheet open={sheet === "history"} onClose={close} onClosed={focusOpener} title="Transcripts">
        <NoticeBar inList />
        <History />
        <Toasts className="absolute inset-x-4 bottom-[max(1rem,env(safe-area-inset-bottom))]" />
      </Sheet>
      <Sheet open={!!sheet && sheet !== "history"} onClose={close} onClosed={focusOpener} title="Settings"><Settings page={page.current!} /></Sheet>
    </>
  );
}

function Drop() {
  const [over, setOver] = useState(false);
  useEffect(() => {
    const files = (ev: DragEvent) => !!ev.dataTransfer?.types.includes("Files");
    const move = (ev: DragEvent) => { if (files(ev)) { ev.preventDefault(); setOver(true); } };
    const leave = (ev: DragEvent) => { if (!ev.relatedTarget) setOver(false); };
    const drop = (ev: DragEvent) => { setOver(false); if (files(ev)) { ev.preventDefault(); openSheet(null); openFile(ev.dataTransfer!.files[0]); } };
    addEventListener("dragover", move); addEventListener("dragleave", leave); addEventListener("drop", drop);
    return () => { removeEventListener("dragover", move); removeEventListener("dragleave", leave); removeEventListener("drop", drop); };
  }, []);
  return (
    over && <div aria-hidden="true" className="drop pointer-events-none fixed inset-3 z-[60] grid place-items-center rounded-[1.75rem] border-2 border-dashed border-primary bg-background/92 text-4xl font-semibold tracking-tight">Drop to transcribe</div>
  );
}

/** Keeps the newest words in view, unless the reader has scrolled up. */
function Follow() {
  const s = useApp(openSession), stick = useRef(true), shown = useRef<string>(undefined), [away, setAway] = useState(false);
  useEffect(() => {
    const page = document.scrollingElement!;
    const on = () => { stick.current = page.scrollHeight - page.scrollTop - innerHeight < 90; setAway(!stick.current); };
    addEventListener("scroll", on, { passive: true });
    return () => removeEventListener("scroll", on);
  }, []);
  useEffect(() => {
    const page = document.scrollingElement!;
    if (s?.id !== shown.current) { shown.current = s?.id; stick.current = !!s?.live; page.scrollTop = 0; }
    if (stick.current && s?.live) page.scrollTop = page.scrollHeight;
  }, [s]);
  if (!away || !s?.live) return null;
  return (
    <Button id="newest" size="icon" aria-label="Newest words" className="fixed right-[max(1rem,env(safe-area-inset-right))] bottom-50 z-20 bg-string text-background hover:bg-string/90"
      onClick={() => { stick.current = true; document.scrollingElement!.scrollTop = document.scrollingElement!.scrollHeight; }}><ArrowDownIcon className="size-5" /></Button>
  );
}
