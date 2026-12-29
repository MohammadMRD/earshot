import { lazy, Suspense, useEffect, useRef, useState } from "react";
import { AnimatePresence, motion, MotionConfig } from "motion/react";
import { ArrowDownToLineIcon, InfoIcon, LanguagesIcon, XIcon } from "lucide-react";
import { Dock, LIFT } from "@/components/dock";
import { Mark } from "@/components/mark";
import { Transcript } from "@/components/transcript";
import { BlurFade } from "@/components/ui/blur-fade";
import { Button } from "@/components/ui/button";
import { Sheet } from "@/components/ui/sheet";
import { dismissNotice, dismissToast, flush, focusOpener, hasPack, installApp, needsIOSHint, openFile, openSheet, saveText, useApp } from "@/lib/app";
import { htmlLang, nativeNames, type Pack } from "@/lib/engine";

const Languages = lazy(() => import("@/components/languages")), About = lazy(() => import("@/components/about"));

export function App() {
  const phase = useApp(s => s.phase), ready = useApp(hasPack), blank = useApp(s => !s.sessions.length);
  const packs = useApp(s => s.packs), installs = useApp(s => s.installs), suggested = useApp(s => s.suggested);
  // a pack picked in the language list takes the suggestion's place
  const picked = Object.keys(installs).find(f => installs[f].ctrl) || suggested;
  const idle = useApp(s => s.mode === "idle"), waiting = useApp(s => s.shell === "pending");
  // while idle only: another tab may remove the last pack during a recording, which still needs its Stop
  const offer = phase === "ready" && !ready && idle ? packs.find(p => p.file === picked) || packs[0] : undefined;
  const lifted = blank, was = useRef(ready);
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
            {phase !== "loading" && (blank ? <Opening offer={offer} ready={ready} /> : <Transcript />)}
          </main>
          {phase === "ready" && <Dock pack={offer} lifted={lifted} />}
          {lifted && phase === "ready" && <div className="shrink-0" style={{ height: `${LIFT * 100}dvh` }} />}
        </div>
        <Toasts low={lifted} />
        <Drop />
        <Sheets />
        <Follow />
      </>
    </MotionConfig>
  );
}

function Header() {
  const shell = useApp(s => s.shell), ready = useApp(hasPack), phase = useApp(s => s.phase), canInstall = useApp(s => s.canInstall);
  const status = phase === "loading" ? "Starting" : phase === "failed" ? "Could not start"
    : shell === "failed" ? "Needs a connection to open" : shell === "pending" ? "Saving for offline use" : ready ? "Ready for offline use" : "Needs a language pack";
  return (
    <header className="flex items-center justify-between gap-2 pt-[max(0.625rem,env(safe-area-inset-top))] pr-[max(0.5rem,env(safe-area-inset-right))] pl-[max(1.25rem,env(safe-area-inset-left))] sm:pt-4 sm:pr-5 sm:pl-7">
      <div className="flex min-w-0 items-center gap-3">
        <Mark className="h-7 shrink-0 max-[22rem]:h-6" />
        <div className="min-w-0">
          <h1 className="text-lg leading-tight font-semibold tracking-tight">Earshot</h1>
          <p id="offline" role="status" className="truncate text-[0.8125rem] leading-tight text-muted-foreground">{status}</p>
        </div>
      </div>
      <nav aria-label="App" inert={shell === "pending"} className="flex text-muted-foreground *:max-sm:w-11 *:max-sm:px-0">
        {canInstall && <Button id="install" variant="ghost" onClick={installApp}><ArrowDownToLineIcon className="size-5" /><span className="max-sm:sr-only">Install app</span></Button>}
        <Button id="open-packs" variant="ghost" onClick={() => openSheet("packs")}><LanguagesIcon className="size-5" /><span className="max-sm:sr-only">Languages</span></Button>
        <Button id="open-about" variant="ghost" onClick={() => openSheet("about")}><InfoIcon className="size-5" /><span className="max-sm:sr-only">About</span></Button>
      </nav>
    </header>
  );
}

/** Before there is any text: the language on offer, or an invitation to speak. */
function Opening({ offer, ready }: { offer?: Pack; ready: boolean }) {
  return (
    <div id={ready ? "empty" : "setup"} className="flex flex-1 flex-col items-center justify-end px-6 pb-6 text-center">
      {offer ? <Offer key={offer.file} p={offer} /> : ready && (
        <BlurFade key="ready" direction="up" offset={14} duration={0.5}>
          <h2 className="text-[clamp(2.5rem,11vw,4.5rem)] leading-[1.05] font-semibold tracking-[-0.035em] text-balance">Say something.</h2>
          <p className="mx-auto mt-4 max-w-sm text-lg leading-relaxed text-pretty text-muted-foreground">Press Record and speak, or open an audio or video file.<span className="pointer-coarse:hidden"> You can drop one here too.</span></p>
          {needsIOSHint && <p className="ios mx-auto mt-3 max-w-sm text-muted-foreground">To keep Earshot on this device, tap Share, then “Add to Home Screen”.</p>}
        </BlurFade>
      )}
    </div>
  );
}
function Offer({ p }: { p: Pack }) {
  const names = nativeNames(p), size = names.length > 2 ? "text-[clamp(1.75rem,8vw,3.25rem)] leading-[1.25]" : "text-[clamp(3.5rem,19vw,8rem)] leading-[1.25]";
  return (
    <>
      <BlurFade direction="up" offset={18} duration={0.55}>
        <p className={`names font-bold tracking-[-0.03em] text-balance ${size}`}>
          {names.map(({ name, code }, i) => <span key={code}>{i > 0 && ", "}<bdi lang={htmlLang(code)}>{name}</bdi></span>)}
        </p>
        <p className="sub mt-1 text-lg text-muted-foreground">{p.name}</p>
      </BlurFade>
      <h2 className="mt-7 max-w-xs text-lg leading-snug font-medium text-balance">Download a language once, then transcribe with no connection.</h2>
      <p className="mt-2 max-w-xs text-[0.9375rem] text-balance text-muted-foreground">Your audio never leaves this device.</p>
      {needsIOSHint && <p className="ios mt-4 max-w-sm rounded-xl bg-secondary px-4 py-3 text-[0.9375rem]">On iPhone or iPad, first tap Share, then “Add to Home Screen”, and open Earshot from there. The installed app keeps its own copy of each language.</p>}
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
        <Button onClick={saveText}>Save text</Button>
        <Button variant="ghost" onClick={flush}>Try again</Button>
      </div>
    </div>
  );
}

function NoticeBar() {
  const n = useApp(s => s.notice);
  return (
    <div className="mx-auto w-full max-w-3xl px-4 sm:px-7">
      <AnimatePresence initial={false} mode="wait">
        {n && (
          <motion.div key={n.id} role={n.bad ? "alert" : "status"} initial={{ opacity: 0, y: -12, scale: 0.98 }} animate={{ opacity: 1, y: 0, scale: 1 }} exit={{ opacity: 0, scale: 0.98, transition: { duration: 0.12 } }} transition={{ type: "spring", stiffness: 420, damping: 32 }}
            className={`notice mt-3 flex flex-wrap items-center gap-x-2 gap-y-1 rounded-xl py-1.5 pr-1.5 pl-4 ${n.bad ? "bg-primary/14" : "bg-secondary"}`}>
            <p className="flex-1 basis-48 py-2 leading-snug">{n.text}</p>
            {n.action && <Button onClick={() => { dismissNotice(); n.run?.(); }}>{n.action}</Button>}
            <Button variant="ghost" size="icon" aria-label="Dismiss message" onClick={dismissNotice}><XIcon /></Button>
          </motion.div>
        )}
      </AnimatePresence>
    </div>
  );
}

function Toasts({ low }: { low: boolean }) {
  const t = useApp(s => s.toast);
  return (
    <div role="status" className={`pointer-events-none fixed inset-x-4 z-30 grid justify-items-center ${low ? "bottom-[max(1rem,env(safe-area-inset-bottom))]" : "bottom-48"}`}>
      <AnimatePresence>
        {t && (
          <motion.div key={t.id} initial={{ opacity: 0, y: 20, scale: 0.94 }} animate={{ opacity: 1, y: 0, scale: 1 }} exit={{ opacity: 0, y: 8, scale: 0.96 }} transition={{ type: "spring", stiffness: 420, damping: 30 }}
            className="toast pointer-events-auto [grid-area:1/1] flex min-h-12 items-center rounded-full bg-foreground pr-1.5 pl-5 text-background shadow-[0_12px_32px_-10px_rgb(0_30_26/0.55)]">
            <span className={t.undo ? "pr-1" : "py-2 pr-3.5"}>{t.text}</span>
            {t.undo && <>
              <Button variant="ghost" className="h-10 font-semibold hover:bg-background/15 hover:text-background focus-visible:ring-background" onClick={t.undo}>Undo</Button>
              <Button variant="ghost" size="icon" className="size-10 hover:bg-background/15 hover:text-background focus-visible:ring-background" aria-label="Dismiss" onClick={dismissToast}><XIcon /></Button>
            </>}
          </motion.div>
        )}
      </AnimatePresence>
    </div>
  );
}

function Sheets() {
  const sheet = useApp(s => s.sheet), close = () => openSheet(null);
  return (
    <>
      <Sheet open={sheet === "packs"} onClose={close} onClosed={() => focusOpener("packs")} title="Languages" description="Download or remove language packs."><Suspense fallback={<div className="h-[70dvh]" />}><Languages /></Suspense></Sheet>
      <Sheet open={sheet === "about"} onClose={close} onClosed={() => focusOpener("about")} title="About" description="Privacy, storage and licenses."><Suspense fallback={<div className="h-80" />}><About /></Suspense></Sheet>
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
    <AnimatePresence>
      {over && <motion.div aria-hidden="true" initial={{ opacity: 0, scale: 1.02 }} animate={{ opacity: 1, scale: 1 }} exit={{ opacity: 0 }} transition={{ duration: 0.15 }}
        className="drop pointer-events-none fixed inset-3 z-[60] grid place-items-center rounded-[1.75rem] border-2 border-dashed border-primary bg-background/92 text-4xl font-semibold tracking-tight">Drop to transcribe</motion.div>}
    </AnimatePresence>
  );
}

/** Keeps the newest words in view, unless the reader has scrolled up. */
function Follow() {
  const sessions = useApp(s => s.sessions), stick = useRef(true);
  useEffect(() => {
    const page = document.scrollingElement!;
    const on = () => { stick.current = page.scrollHeight - page.scrollTop - innerHeight < 90; };
    addEventListener("scroll", on, { passive: true });
    return () => removeEventListener("scroll", on);
  }, []);
  const count = useRef(0);
  useEffect(() => {
    const page = document.scrollingElement!;
    if (sessions.length > count.current && sessions.at(-1)?.live) stick.current = true;
    count.current = sessions.length;
    if (stick.current && sessions.at(-1)?.live) page.scrollTop = page.scrollHeight;
  }, [sessions]);
  return null;
}
