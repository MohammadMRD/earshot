import { useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent, type MouseEvent } from "react";
import { animate, motion, useMotionValue, useTransform } from "motion/react";
import { ChevronDownIcon, FileAudioIcon, PauseIcon, SquareIcon } from "lucide-react";
import { SoundString, type StringMode } from "@/components/sound-string";
import { Button } from "@/components/ui/button";
import { DropdownMenu, DropdownMenuContent, DropdownMenuGroup, DropdownMenuLabel, DropdownMenuRadioGroup, DropdownMenuRadioItem, DropdownMenuTrigger } from "@/components/ui/dropdown-menu";
import { Progress } from "@/components/ui/progress";
import { chooseLang, clock, installPack, openFile, openSheet, pressKey, pressSide, recordedTime, useApp, type Install, type Mode } from "@/lib/app";
import { dirOf, engine, htmlLang, mb, type Pack } from "@/lib/engine";

const spring = { type: "spring", stiffness: 420, damping: 30 } as const;
export const LIFT = 0.11;  // of the viewport height, while there is no text
const LABEL: Record<Mode, string> = { idle: "Record", starting: "Starting", live: "Stop", pausing: "Pausing", paused: "Resume", resuming: "Resuming", stopping: "Finishing", file: "Cancel" };

const LISTENING: Mode[] = ["live", "pausing", "paused", "resuming"];

/** The one control of the app, on its string. `pack` is the language offered while none is installed. */
export function Dock({ pack, lifted }: { pack?: Pack; lifted: boolean }) {
  const mode = useApp(s => s.mode), fileDone = useApp(s => s.progress);
  const install = useApp(s => pack && s.installs[pack.file]);
  const energy = useMotionValue(0), y = useMotionValue(0), was = useRef(lifted);
  // Sinks to the bottom edge when text arrives. By hand, because Motion's layout animation takes page scroll for
  // movement of a sticky element.
  useLayoutEffect(() => {
    if (was.current === lifted) return;
    was.current = lifted;
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    y.set(y.get() + (lifted ? LIFT : -LIFT) * innerHeight);
    animate(y, 0, { type: "spring", stiffness: 170, damping: 24 });
  }, [lifted, y]);
  // The key that ended a recording may be gone: Finish always, Stop when its language was removed meanwhile. The
  // keyboard goes on from the big key, or from the download in its place.
  const pressed = useRef(false);
  useEffect(() => {
    if (mode === "idle" && pressed.current && document.activeElement === document.body) document.querySelector<HTMLElement>("#rec, #first-download")?.focus({ preventScroll: true });
    if (mode !== "stopping") pressed.current = false;
  }, [mode]);
  const loading = !!install?.ctrl;
  const string: StringMode = pack ? (loading ? "progress" : "idle") : mode === "live" ? "live" : mode === "file" ? "progress" : mode === "idle" || mode === "pausing" || mode === "paused" ? "idle" : "busy";
  const progress = pack ? (install ? install.done / install.total : 0) : fileDone;
  const waiting = useApp(s => s.shell === "pending");
  return (
    <motion.section
      inert={waiting} layoutRoot style={{ y }}
      aria-label={pack ? "First download" : "Recorder"}
      className="sticky bottom-0 z-20 bg-background pb-[max(0.75rem,env(safe-area-inset-bottom))] before:pointer-events-none before:absolute before:inset-x-0 before:bottom-full before:h-10 before:bg-linear-to-t before:from-background before:to-transparent"
    >
      <div onClick={() => { pressed.current = true; }} className="relative grid h-32 place-items-center short:h-28">
        <SoundString mode={string} progress={progress} energy={energy} className="absolute inset-0 size-full" />
        {pack ? <DownloadKey pack={pack} loading={loading} failed={!!install?.error} waiting={waiting} /> : <><RecordKey mode={mode} energy={energy} /><SideKey mode={mode} /></>}
      </div>
      {pack ? <DownloadInfo install={install} name={pack.name} /> : <Controls mode={mode} />}
    </motion.section>
  );
}

// ---- record ----
/**
 * A press belongs to the action it started on. If a file ends while Cancel is held, letting go must not open the
 * microphone. A click without a press comes from assistive technology and means what the button says now. The second
 * click of a double click is not meant for the button that the first one made of this.
 */
function usePress(mode: Mode, act: () => void) {
  const action = `${mode} ${useApp(s => s.run)}`, now = useRef(action), pressed = useRef<string | null>(null);
  useLayoutEffect(() => { now.current = action; }, [action]);
  const press = (up: "pointerup" | "keyup") => {
    pressed.current = action;
    addEventListener(up, () => setTimeout(() => { pressed.current = null; }), { once: true });  // after the click
  };
  return {
    onPointerDown: () => press("pointerup"),
    onKeyDown: (e: KeyboardEvent) => { if (e.repeat) e.preventDefault(); else if (e.key === "Enter" || e.key === " ") press("keyup"); },
    onClick: (e: MouseEvent) => { if (e.detail < 2 && (!pressed.current || pressed.current === now.current)) act(); },
  };
}

function RecordKey({ mode, energy }: { mode: Mode; energy: ReturnType<typeof useMotionValue<number>> }) {
  const done = useApp(s => s.done) && mode === "idle", busy = mode.endsWith("ing"), press = usePress(mode, pressKey);
  const skin = useTransform(energy, v => 1 + v * 0.62), bezel = useTransform(energy, v => 1 + v * 0.16);
  const shape = done ? { width: 30, height: 30, borderRadius: 15, scale: 0 }
    : busy && mode !== "pausing" ? { width: 12, height: 12, borderRadius: 6, scale: 1 }
    : mode === "idle" || mode === "pausing" || mode === "paused" ? { width: 30, height: 30, borderRadius: 15, scale: 1 }
    : { width: 26, height: 26, borderRadius: 7, scale: 1 };
  return (
    <motion.button
      {...press}
      type="button" id="rec" data-mode={mode} data-done={done || undefined} aria-disabled={busy || undefined}
      aria-label={{ ...LABEL, live: "Stop recording", paused: "Resume recording", file: "Cancel transcription" }[mode]}
      whileTap={{ scale: 0.92 }} transition={spring}
      className="group relative grid size-24 aria-disabled:cursor-default place-items-center rounded-full outline-none focus-visible:ring-[3px] focus-visible:ring-ring focus-visible:ring-offset-4 focus-visible:ring-offset-background"
    >
      <motion.span className="absolute inset-1 rounded-full bg-primary/20" style={{ scale: skin }} />
      <motion.span className="absolute -inset-1 rounded-full border border-string/25 bg-background" style={{ scale: bezel }} />
      <motion.span
        layoutId="key" layoutDependency="record" transition={spring} style={{ borderRadius: 999 }}
        className="absolute inset-1.5 bg-primary shadow-[0_10px_24px_-10px_var(--primary)] transition-colors duration-300 group-data-[done]:bg-string group-data-[done]:shadow-none group-data-[mode=resuming]:bg-string group-data-[mode=starting]:bg-string group-data-[mode=stopping]:bg-string"
      />
      <motion.span className="relative bg-primary-foreground group-aria-disabled:bg-background" initial={false} animate={shape} transition={spring} />
      <svg viewBox="0 0 32 32" className="absolute size-9 fill-none stroke-background" strokeWidth="3.500" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
        <motion.path d="M7 17l6 6L25 10" initial={false} animate={{ pathLength: done ? 1 : 0, opacity: done ? 1 : 0 }} transition={{ duration: done ? 0.35 : 0.12, delay: done ? 0.12 : 0, ease: [0.2, 0.7, 0.2, 1] }} />
      </svg>
    </motion.button>
  );
}

/** Pause while recording, Finish while paused. Beside the big key, out of the flow, so nothing moves for it. */
function SideKey({ mode }: { mode: Mode }) {
  const press = usePress(mode, pressSide), finish = mode === "paused" || mode === "resuming";
  if (!LISTENING.includes(mode)) return null;
  const Icon = finish ? SquareIcon : PauseIcon;
  return (
    <div className="absolute inset-y-0 right-0 left-[calc(50%+3.25rem)] grid max-w-24 place-items-center">
      <button
        {...press} type="button" id="side" aria-label={finish ? "Finish recording" : "Pause recording"} aria-disabled={mode === "pausing" || undefined}
        className="group relative grid w-[min(3rem,100%)] place-items-center rounded-full outline-none aria-disabled:cursor-default"
      >
        <span className="grid aspect-square w-full place-items-center rounded-full border border-input bg-secondary text-secondary-foreground transition-[background-color,scale] duration-200 group-hover:bg-accent group-focus-visible:ring-[3px] group-focus-visible:ring-ring group-active:scale-[0.96] group-aria-disabled:text-muted-foreground motion-reduce:group-active:scale-100">
          <Icon className={finish ? "size-4 fill-current" : "size-5"} aria-hidden="true" />
        </span>
        <span aria-hidden="true" className="absolute top-full mt-0.5 rounded-full bg-background px-0.5 text-sm leading-tight font-medium whitespace-nowrap">{finish ? "Finish" : "Pause"}</span>
      </button>
    </div>
  );
}

function Controls({ mode }: { mode: Mode }) {
  const file = useRef<HTMLInputElement>(null), idle = mode === "idle", percent = useApp(s => Math.round(s.progress * 100));
  const side = `flex min-w-0 transition-opacity duration-300 ${idle ? "" : "pointer-events-none invisible opacity-0 [transition:opacity_.3s,visibility_0s_.3s]"}`;
  return (<>
    {mode === "file" && <div className="sr-only"><Progress value={percent} aria-label="Transcription progress" /></div>}
    <div className="mx-auto grid max-w-3xl grid-cols-[minmax(0,1fr)_auto_minmax(0,1fr)] items-center gap-1 px-2 sm:px-6">
      <div className={side}><LanguageSelect disabled={!idle} /></div>
      <div id="rec-label" aria-hidden="true" className="flex h-11 min-w-20 items-center justify-center gap-2 text-lg font-semibold whitespace-nowrap tabular-nums max-[26rem]:text-base max-[13rem]:hidden">
        <span className={mode.endsWith("ing") ? "text-muted-foreground" : ""}>{LABEL[mode]}</span>
        {LISTENING.includes(mode) && <Clock />}
        {mode === "file" && <span className="font-normal text-muted-foreground">{percent}%</span>}
      </div>
      <div className={`${side} justify-end`}>
        <Button id="open-file" variant="ghost" disabled={!idle} onClick={() => file.current!.click()}><FileAudioIcon className="max-[26rem]:hidden" />Open file</Button>
        <input ref={file} id="file" type="file" hidden accept="audio/*,video/*,.ogg,.oga,.opus,.m4a,.mkv"
          onChange={e => { const f = e.target.files?.[0]; e.target.value = ""; openFile(f); }} />
      </div>
    </div>
  </>);
}

function Clock() {
  const [, tick] = useState(0), s = recordedTime();
  useEffect(() => { const t = setInterval(() => tick(recordedTime()), 250); return () => clearInterval(t); }, []);
  return <span id="clock" className="font-normal text-muted-foreground">{clock(s)}{s >= 25 * 60 && " of 30:00"}</span>;
}

function LanguageSelect({ disabled }: { disabled: boolean }) {
  const packs = useApp(s => s.packs).filter(p => p.installed), value = useApp(s => s.choice), code = value.split("|")[1];
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild disabled={disabled}>
        <Button id="lang" variant="ghost" aria-label={`Spoken language: ${code ? engine.langName(code) : "detect automatically"}`} className="min-w-0 max-w-full shrink">
          <span className="truncate" lang={code && htmlLang(code)}>{code ? engine.langName(code) : <>Auto<span className="max-[26rem]:hidden">-detect</span></>}</span><ChevronDownIcon className="text-muted-foreground" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent side="top" align="start" className="max-h-[min(60dvh,var(--radix-dropdown-menu-content-available-height))]">
        <DropdownMenuRadioGroup value={value} onValueChange={chooseLang}>
          <DropdownMenuRadioItem value="auto">Detect automatically</DropdownMenuRadioItem>
          {packs.map(p => (
            <DropdownMenuGroup key={p.file}>
              <DropdownMenuLabel>{p.name}</DropdownMenuLabel>
              {p.langs.map(c => <DropdownMenuRadioItem key={c} value={`${p.file}|${c}`} lang={htmlLang(c)}><bdi dir={dirOf(c)}>{engine.langName(c)}</bdi></DropdownMenuRadioItem>)}
            </DropdownMenuGroup>
          ))}
        </DropdownMenuRadioGroup>
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

// ---- first download ----
function DownloadKey({ pack, loading, failed, waiting }: { pack: Pack; loading: boolean; failed: boolean; waiting: boolean }) {
  const ctrl = useApp(s => s.installs[pack.file]?.ctrl);
  return (
    <motion.button
      type="button" id="first-download" disabled={waiting} whileTap={{ scale: 0.95 }} transition={spring}
      onClick={() => loading ? ctrl?.abort() : installPack(pack.file)}
      className="relative h-16 rounded-full px-9 text-lg font-semibold outline-none focus-visible:ring-[3px] focus-visible:ring-ring focus-visible:ring-offset-4 focus-visible:ring-offset-background"
    >
      <span className="absolute -inset-x-3 inset-y-0 rounded-full bg-background" />
      <motion.span layoutId="key" layoutDependency="download" transition={spring} style={{ borderRadius: 999 }}
        className={`absolute inset-0 transition-colors duration-300 ${loading || waiting ? "bg-secondary" : "bg-primary shadow-[0_10px_24px_-10px_var(--primary)]"}`} />
      <span className={`relative ${loading || waiting ? "text-secondary-foreground" : "text-primary-foreground"}`}>
        {waiting ? "Getting ready" : loading ? "Cancel" : failed ? "Try again" : `Download ${mb(pack.bytes)}`}
      </span>
    </motion.button>
  );
}
function DownloadInfo({ install, name }: { install?: Install; name: string }) {
  const loading = !!install?.ctrl;
  return (
    <div className="mx-auto flex min-h-22 max-w-md short:min-h-11 flex-col items-center gap-1 px-6 text-center">
      {loading ? (
        <div className="py-2.5 text-lg tabular-nums">
          <div className="sr-only"><Progress value={(100 * install.done) / install.total} aria-label={`Downloading ${name}`} /></div>
          {!install.done ? <span className="text-muted-foreground">Connecting</span>
            : install.done >= install.total ? <span className="text-muted-foreground">Checking the download</span>
            : <><span className="font-semibold">{(install.done / 1e6).toFixed(1)}</span><span className="text-muted-foreground"> of {mb(install.total)}</span></>}
        </div>
      ) : <>
        {install?.error && <p role="alert" id="first-error" className={install.soft ? "text-muted-foreground" : "font-medium text-destructive"}>{install.error}</p>}
        <Button variant="ghost" id="setup-other" onClick={() => openSheet("languages")}>Choose another language</Button>
      </>}
    </div>
  );
}
