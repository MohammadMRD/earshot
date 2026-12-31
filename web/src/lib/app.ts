import { useSyncExternalStore } from "react";
import { engine, langName, loadEngine, mb, type EngineEvent, type LiveSession, type Pack, type Word } from "./engine";
import { pluck, setLevel } from "./meter";
import * as store from "./store";

const LANG = "earshot.lang", LOOK = "earshot.look", OPEN = "earshot.open";

// ---- state ----
export type Install = { done: number; total: number; ctrl?: AbortController; error?: string; soft?: boolean };
export type Session = {
  id: string; at: number; lang: string | null; title: string | null; file: string | null; seconds: number | null; rev: number;
  stored: boolean;  // was in the database; if it is not there now, it was deleted
  batches: Word[][];  // words as they were committed; a batch never changes, so its rendering is memoized
  open: Word[]; tail: Word[]; live: boolean;
  pauses?: number[];  // in recorded seconds
  url?: string; wav?: Blob;  // in memory only
};
export type Mode = "idle" | "starting" | "live" | "pausing" | "paused" | "resuming" | "stopping" | "file";
export type Look = "system" | "light" | "dark";
export type Panel = "history" | "general" | "languages" | "about";
export type Notice = { id: number; text: string; bad?: boolean; quiet?: boolean; action?: string; run?: () => void };
export type Toast = { id: number; text: string; undo?: () => void };
type State = {
  phase: "loading" | "ready" | "failed"; packs: Pack[]; shell: "pending" | "ready" | "failed"; suggested: string;
  installs: Record<string, Install>; choice: string; mode: Mode; done: boolean; progress: number;
  sessions: Session[]; notice: Notice | null; toast: Toast | null; canInstall: boolean;
  sheet: Panel | null; look: Look;
  open: string | null;      // the transcript on the page; null is the start screen
  deleting: string[] | null;  // asked about right now
  playing: string | null;
  run: number;        // counts recordings and files, so a press can tell which one it was meant for
  elsewhere: string[];  // sessions another tab is still recording
  unsaved: string[];  // sessions the browser refused to store; kept trying
};
let state: State = {
  phase: "loading", packs: [], shell: "pending", suggested: "", installs: {}, choice: "auto", mode: "idle", done: false,
  progress: 0, sessions: [], notice: null, toast: null, canInstall: false, sheet: null,
  look: "system", open: null, deleting: null, playing: null, run: 0, elsewhere: [], unsaved: [],
};
const listeners = new Set<() => void>();
const set = (patch: Partial<State>) => { state = { ...state, ...patch }; for (const l of listeners) l(); };
const subscribe = (l: () => void) => { listeners.add(l); return () => { listeners.delete(l); }; };
/** The selector must return a value that is stable while nothing changed. */
export const useApp = <T,>(pick: (s: State) => T) => useSyncExternalStore(subscribe, () => pick(state));

export const hasPack = (s: State) => s.packs.some(p => p.installed);
export const wordsOf = (s: Session) => s.batches.flat();
export const hasWords = (s: Session) => s.batches.length > 0;
export const isLive = (s: Session) => (x: State) => s.live || x.elsewhere.includes(s.id);
export const openSession = (s: State) => s.sessions.find(x => x.id === s.open);
/** Of one that is recorded, here or in another tab: its length is known only while it is paused. */
export const isPaused = (s: Session) => s.seconds !== null && s.pauses?.at(-1) === s.seconds;
/** What a transcript is called when it has no name of its own. */
export const autoName = (s: Session) => s.file || "Recording";
export const nameOf = (s: Session) => s.title || autoName(s);

const read = (k: string) => { try { return localStorage.getItem(k); } catch { return null; } };
const write = (k: string, v: string) => { try { localStorage.setItem(k, v); } catch {} };
const readLook = () => { const l = read(LOOK); return l === "light" || l === "dark" ? l : "system"; };
const night = matchMedia("(prefers-color-scheme: dark)");
function paint(look: Look) {
  const dark = look === "dark" || (look === "system" && night.matches);
  document.documentElement.classList.toggle("dark", dark);
  document.querySelector<HTMLMetaElement>("meta[name=theme-color]")!.content = dark ? "#071614" : "#eff4f2";
  set({ look });
}
export function setLook(look: Look) { write(LOOK, look); paint(look); }
night.addEventListener("change", () => paint(state.look));
addEventListener("storage", ev => { if (ev.key === LOOK) paint(readLook()); });
paint(readLook());

// ---- messages ----
const ERRORS: Record<string, string> = {
  offline: "No connection. Connect to the internet for this one download, then try again.",
  unreachable: "huggingface.co, where the languages come from, cannot be reached. Try again later or on another network.",
  quota: "Not enough storage on this device. Free some space or remove another language, then try again.",
  integrity: "The download arrived damaged, so it was discarded. Try again.",
  http: "The download server did not answer properly. Try again in a few minutes.",
  aborted: "Download cancelled.",
  "mic-denied": "Microphone access is blocked. Allow it for this site in your browser settings, then press Record.",
  "mic-missing": "No microphone found. Connect one, then press Record.",
  "mic-busy": "The microphone could not be opened. Close other apps that use it, then press Record.",
  hidden: "Keep Earshot in view while it records, then press Record again.",
  decode: "This file could not be read as audio. Try another format, such as MP3, M4A or WAV.",
  "no-pack": "No downloaded language fits. Open Languages and download one.",
};
const explain = (err: any) => ERRORS[err?.code === "offline" && navigator.onLine ? "unreachable" : err?.code] || `Something went wrong: ${err?.message || err}`;
let nextId = 1;
const notice = (text: string, more: Omit<Notice, "id" | "text"> = {}) => set({ notice: { id: nextId++, text, ...more } });
const fail = (err: unknown) => notice(explain(err), { bad: true });
export const dismissNotice = () => set({ notice: null });

let toastTimer: ReturnType<typeof setTimeout> | undefined, toastGone: (() => void) | undefined;
// An undo stays until used or dismissed; plain messages leave by themselves.
function toast(text: string, undo?: () => void, gone?: () => void) {
  clearTimeout(toastTimer); toastGone?.(); toastGone = gone;
  set({ toast: { id: nextId++, text, undo: undo && (() => { toastGone = undefined; dismissToast(); undo(); }) } });
  if (!undo) toastTimer = setTimeout(dismissToast, 4000);
}
export function dismissToast() { toastGone?.(); toastGone = undefined; set({ toast: null }); }

let opener: Element | null = null;
export function openSheet(sheet: State["sheet"]) { if (!state.sheet) opener = document.activeElement; if (sheet === "history") syncAll(); set({ sheet }); }
/** Back to what opened the sheet. Safari does not focus a clicked button, and a notice is gone by now. */
export function focusOpener() {
  const to = opener instanceof HTMLElement && opener.isConnected && opener !== document.body ? opener : document.getElementById("main");
  to?.focus({ preventScroll: true });
}

// ---- install as an app ----
let installPrompt: any;
addEventListener("beforeinstallprompt", ev => { ev.preventDefault(); installPrompt = ev; set({ canInstall: true }); });
addEventListener("appinstalled", () => set({ canInstall: false }));
export async function installApp() {
  set({ canInstall: false });  // a prompt can be used once
  await installPrompt?.prompt(); installPrompt = null;
}
export const needsIOSHint = !(navigator as any).standalone &&
  (/iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1));

// ---- language packs ----
const patchInstall = (file: string, v: Install | null) => {
  const installs = { ...state.installs };
  if (v) installs[file] = v; else delete installs[file];
  set({ installs });
};
export async function installPack(file: string) {
  if (state.installs[file]?.ctrl) return;
  const pack = state.packs.find(p => p.file === file)!, ctrl = new AbortController(), first = !hasPack(state);
  let total = pack.bytes || 1, queued = 0;
  patchInstall(file, { done: 0, total, ctrl });
  try {
    await engine.installPack(file, {
      signal: ctrl.signal,
      onProgress(done, t) {
        if (t) total = t;
        cancelAnimationFrame(queued);  // chunks arrive faster than frames
        queued = requestAnimationFrame(() => patchInstall(file, { done, total, ctrl }));
      },
    });
    cancelAnimationFrame(queued);
    const packs = await engine.listPacks();
    if (first) chooseLang(pack.langs.length === 1 ? `${file}|${pack.langs[0]}` : "auto");
    const { [file]: _, ...installs } = state.installs;
    set({ packs, installs });
    if (first) pluck();
    else if (!state.sheet) toast(`Downloaded: ${pack.name}`);
    engine.requestPersistence().catch(() => false);
    engine.init().catch(fail);
  } catch (err) {
    cancelAnimationFrame(queued);
    const soft = ctrl.signal.aborted;
    patchInstall(file, { done: 0, total, error: soft ? ERRORS.aborted : explain(err), soft });
  }
}
export async function removePack(file: string) {
  let error = "";
  try { await engine.removePack(file); } catch (err) { error = explain(err); }
  await refreshPacks();
  if (error) patchInstall(file, { done: 0, total: 1, error });  // after the refresh, which clears the messages of packs that are here
  if (state.unsaved.length) flush();  // there is room again
}
/** This tab or another one installed or removed a pack. */
async function refreshPacks() {
  const packs = await engine.listPacks(), here = new Set(packs.filter(p => p.installed).map(p => p.file));
  set({ packs, installs: Object.fromEntries(Object.entries(state.installs).filter(([f, i]) => i.ctrl || !here.has(f))) });
  setChoice(state.choice);
}
export function chooseLang(choice: string) { write(LANG, choice); set({ choice }); }
function setChoice(choice: string) {
  const [file, lang] = choice.split("|");
  set({ choice: state.packs.some(p => p.installed && p.file === file && p.langs.includes(lang)) ? choice : "auto" });
}
function engineChoice() {
  const [file, lang] = state.choice.split("|");
  return lang ? { file, lang } : { lang: "auto" };
}

// ---- transcripts ----
const restore = (s: store.Saved, stored = true): Session => ({ ...s, stored, batches: split(s.words), open: [], tail: [], live: false });
const sorted = (list: Session[]) => list.sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : 1));

// Locks that other tabs can see. The browser lets go of them when this tab closes or crashes.
const LIVE = "earshot.live:", UNDO = "earshot.undo:";  // a session this tab still has to store; one it can bring back
const hold = (name: string) => new Promise<() => void>((got, failed) => navigator.locks.request(name, { mode: "shared", ifAvailable: true },
  lock => lock ? new Promise<void>(got) : got(() => {})).catch(failed));
const whenFree = (name: string) => navigator.locks.request(name, () => {});
const held = new Map<string, Promise<() => void>>();  // from the start of a recording until its text is stored
const letGo = (id: string) => { held.get(id)?.then(free => free()); held.delete(id); };
async function recordedElsewhere() {
  const { held: locks = [] } = await navigator.locks.query();
  return locks.filter(l => l.name!.startsWith(LIVE)).map(l => l.name!.slice(LIVE.length)).filter(id => !held.has(id));
}
async function watchOthers() {
  for (const id of await recordedElsewhere()) if (!state.elsewhere.includes(id)) {
    set({ elsewhere: [...state.elsewhere, id] });
    takeOver(id);
  }
}
const waiting = new Set<string>();
const leftovers = new Set<string>();  // left behind by a closed tab and still not stored; other tabs try too
const recover = (id: string) => navigator.locks.request(LIVE + id, () => store.recover(id));
/** Once the tab that records a session is done or gone: stores what it left behind and shows the result. */
async function takeOver(id: string) {
  if (waiting.has(id)) return;
  waiting.add(id);
  try { await recover(id); }
  catch (err) {
    console.warn("recover:", err);
    const s = store.left(id);
    if (s) leftovers.add(id);
    if (s) set({ sessions: sorted([...state.sessions.filter(s => s.id !== id), restore(s, s.stored)]), unsaved: [...new Set([...state.unsaved, id])] });
  }
  waiting.delete(id);
  set({ elsewhere: state.elsewhere.filter(x => x !== id) });
  syncSession(id);
}

const toSave = (s: Session, words = wordsOf(s)): store.Saved =>
  ({ id: s.id, at: s.at, lang: s.lang, title: s.title, file: s.file, seconds: s.seconds, rev: s.rev, ...(s.pauses && { pauses: s.pauses }), words: words.map(({ text, start, join }) => ({ text, start, join })) });
let rev = 0;
/** All words on the page, the guess too. Only the tab that records makes later snapshots. */
function snapshot(s: Session) {
  if (held.has(s.id)) rev = Math.max(rev + 1, Date.now());
  return { ...toSave(s, [...wordsOf(s), ...s.open, ...s.tail]), ...(held.has(s.id) && { rev }) };
}
let every = 1000;  // the most a crash can cost
let leftRev = 0;  // the last snapshot left behind
const saving = new Map<string, number>();  // the latest snapshot on its way to the database
const dirty = new Set<string>();  // sessions of this tab whose text differs from the stored record
let saveTimer: ReturnType<typeof setTimeout> | undefined, flushed = -every;
function saveSoon(id: string) {
  dirty.add(id);
  const wait = get(id).stored ? flushed + every - performance.now() : 0;  // each change until the first words are stored
  if (wait <= 0) flush(); else saveTimer ??= setTimeout(flush, wait);
}
/** Writes each changed session on its own, so one that does not fit cannot hold back the others. */
export async function flush() {
  clearTimeout(saveTimer); saveTimer = undefined; flushed = performance.now();
  const ids = [...new Set([...dirty, ...state.unsaved])], failed = new Set<string>(), done: string[] = [];
  dirty.clear();
  await Promise.all(ids.map(async id => {
    const s = get(id), now = s && snapshot(s);
    if (s?.live && !now.words.length) return;
    saving.set(id, now?.rev ?? 0);
    try {
      if (leftovers.has(id)) { await recover(id); leftovers.delete(id); }
      else if (now?.words.length) await store.save(now, s.live || !s.stored); else await store.remove([id]);
    } catch (err) {
      console.warn("save:", err);
      if (now?.words.length) failed.add(id); else notDeleted([id]);
    }
    if (failed.has(id)) return;
    if (now?.words.length && !get(id)?.stored) patch(id, () => ({ stored: true }));
    if (held.has(id) && (!now || now.rev >= leftRev)) store.forget(id);  // the database is ahead of it
    if (saving.get(id) !== (now?.rev ?? 0) || dirty.has(id) || get(id)?.live) return;  // later words are not stored yet
    if (now) patch(id, () => ({ rev: now.rev }));
    letGo(id);
    done.push(id);
  }));
  const unsaved = [...state.unsaved.filter(id => !ids.includes(id)), ...failed].filter(id => { const s = get(id); return s && hasWords(s); });
  if (unsaved.length || state.unsaved.length) set({ unsaved });
  for (const id of done) syncSession(id);  // it may have been deleted elsewhere
}
function leave() {
  for (const id of held.keys()) {
    const s = get(id), now = s && snapshot(s);
    if (!now?.words.length) continue;
    if (store.leave({ ...now, stored: s!.stored })) leftRev = now.rev; else every = 100;
  }
  flush();
}
addEventListener("pagehide", leave);
document.addEventListener("visibilitychange", () => { if (document.hidden) leave(); else syncAll(); });
/** Says so, and shows what is still there. */
function notDeleted(ids: string[]) {
  notice(ids.length === 1 ? "The transcript could not be deleted. Try again." : "The transcripts could not be deleted. Try again.", { bad: true });
  for (const id of ids) syncSession(id);
}

const audio = new Map<string, Partial<Session>>();  // recordings of sessions another tab deleted, for as long as it can undo that
/** Another tab changed this session, or a change of this tab failed. */
async function syncSession(id: string) {
  watchOthers();
  try { take(id, await store.load(id)); } catch (err) { console.warn("sync:", err); }
}
/** Does not rely on messages: a tab can close after it stored something and before it told the others. */
async function syncAll() {
  watchOthers();
  try {
    const all = new Map((await store.loadAll()).map(s => [s.id, s]));
    for (const id of new Set([...all.keys(), ...state.sessions.map(s => s.id)])) take(id, all.get(id) ?? null);
  } catch (err) { console.warn("sync:", err); }
}
function take(id: string, saved: store.Saved | null) {
  const mine = get(id);
  if (mine && saved && mine.title !== saved.title) patch(id, () => ({ title: saved.title }));
  if (mine && saved && saved.rev >= mine.rev && !held.has(id) && state.unsaved.includes(id)) {  // another tab stored it
    leftovers.delete(id);
    set({ unsaved: state.unsaved.filter(x => x !== id) });
  }
  // the text is the same, is newer here, or was never stored
  if (mine && (mine.rev === saved?.rev || held.has(id) || state.unsaved.includes(id) || !hasWords(mine))) return;
  if (!saved) {
    if (mine?.url) {
      if (state.playing === id) player.pause();
      audio.set(id, { url: mine.url, wav: mine.wav });
      whenFree(UNDO + id).then(async () => {
        await syncSession(id);  // takes the recording back if the deletion was undone
        const url = audio.get(id)?.url;
        if (url) { URL.revokeObjectURL(url); audio.delete(id); }
      });
    }
    return set({ sessions: state.sessions.filter(s => s.id !== id), open: state.open === id ? null : state.open });
  }
  const { url, wav } = mine ?? audio.get(id) ?? {};
  audio.delete(id);
  set({ sessions: sorted([...state.sessions.filter(s => s.id !== id), { ...restore(saved), url, wav }]) });
}

function split(words: Word[], size = 200) {
  const out: Word[][] = [];
  for (let i = 0; i < words.length; i += size) out.push(words.slice(i, i + size));
  return out;
}
export const BREAK = /^\n+$/;
export const gap = (prev: Word | undefined, w: Word) => !prev || w.join || BREAK.test(w.text) || BREAK.test(prev.text) ? "" : " ";
export const plain = (words: Word[]) => words.map((w, i) => gap(words[i - 1], w) + w.text).join("");
const textOf = (s: Session) => plain(wordsOf(s));

/** Shows a transcript, or the start screen. Not while something runs: that is what the page shows then. */
export function show(id: string | null) {
  if (state.mode !== "idle") return;
  if (state.open !== id) player.pause();
  set({ open: id });
}
/** A tab that reloads, also because the system discarded it, comes back to its transcript. */
subscribe(() => { try { if (state.phase === "ready" && state.open !== sessionStorage.getItem(OPEN)) { if (state.open) sessionStorage.setItem(OPEN, state.open); else sessionStorage.removeItem(OPEN); } } catch {} });
export async function rename(id: string, name: string) {
  const s = get(id), typed = name.trim(), title = !typed || typed === autoName(s) ? null : typed;
  if (title === s.title) return;
  patch(id, () => ({ title }));
  try { await store.rename(id, title); }
  catch (err) {
    console.warn("rename:", err);
    patch(id, () => ({ title: s.title }));
    notice("The new name could not be stored. Try again.", { bad: true });
  }
  syncSession(id);
}

const patch = (id: string, f: (s: Session) => Partial<Session>) =>
  set({ sessions: state.sessions.map(s => s.id === id ? { ...s, ...f(s) } : s) });
const get = (id: string) => state.sessions.find(s => s.id === id)!;

let lastLevel = 0, recorded = 0;
/** The length of the current recording. Pauses do not count. */
export const recordedTime = () => recorded;
function onEvent(id: string, e: EngineEvent) {
  const clear = { open: [], tail: [] };
  switch (e.type) {
    case "quiet":
      if (e.on) notice("No sound for 10 seconds. Check that the microphone is not muted.", { bad: true, quiet: true });
      else if (state.notice?.quiet) dismissNotice();
      return;
    case "level": lastLevel = performance.now(); recorded = e.seconds; return setLevel(Math.min(1, Math.max(0, e.rms || 0)));
    case "progress": return set({ progress: e.done });
    case "error":
      // when the engine lost the microphone no more levels arrive: collect what was recorded
      if (LISTENS.has(state.mode)) setTimeout(() => { if (LISTENS.has(state.mode) && get(id)?.live && performance.now() - lastLevel > 900) stop(); }, 1000);
      return notice(e.message, { bad: true });
    case "missing-pack": {
      const p = state.packs.find(p => p.file === e.file);
      return notice(`This sounds like ${langName(e.lang)}, which is not downloaded yet.`,
        p && { action: `Download ${mb(p.bytes)}`, run: () => { openSheet("languages"); installPack(e.file); } });
    }
    case "lang": return patch(id, () => ({ lang: e.lang }));
    case "partial": {
      const s = get(id), open = e.open || [], tail = e.tail || [], same = plain([...s.open, ...s.tail]) === plain([...open, ...tail]);
      patch(id, () => ({ open, tail }));
      return same ? undefined : saveSoon(id);
    }
    case "commit": patch(id, s => ({ batches: e.words.length ? [...s.batches, e.words] : s.batches, ...clear })); return saveSoon(id);
    case "replace": patch(id, () => ({ batches: split(e.words), ...clear })); return saveSoon(id);
    case "reset": patch(id, () => ({ batches: [], ...clear })); return saveSoon(id);
  }
}
const LISTENS = new Set<Mode>(["live", "paused", "resuming"]);
let before: string | null = null;  // shown before the current recording or file
function begin(more: Partial<Session> = {}) {
  player.pause();
  const { lang } = engineChoice();
  const s: Session = { id: crypto.randomUUID(), at: Date.now(), lang: lang === "auto" ? null : lang, title: null, file: null, seconds: null, rev: 0, stored: false, batches: [], open: [], tail: [], live: true, ...more };
  before = state.open;
  every = store.canLeave() ? 1000 : 100;
  const lock = hold(LIVE + s.id);
  held.set(s.id, lock);
  lock.then(() => store.tell([s.id]));  // the others wait for its end, however it comes
  set({ sessions: [...state.sessions, s], open: s.id, notice: null, run: state.run + 1 });
  return s.id;
}
let doneTimer: ReturnType<typeof setTimeout> | undefined;
function finish(id: string, more: Partial<Session> = {}, guess = false) {
  patch(id, s => ({ live: false, open: [], tail: [], batches: split(guess ? [...wordsOf(s), ...s.open, ...s.tail] : wordsOf(s)), ...more }));
  dirty.add(id); flush();
  set({ mode: "idle", done: true }); pluck();
  clearTimeout(doneTimer); doneTimer = setTimeout(() => set({ done: false }), 1500);
}
function drop(id: string) {
  const s = get(id);
  if (s?.url) URL.revokeObjectURL(s.url);
  set({ sessions: state.sessions.filter(s => s.id !== id), mode: "idle", open: get(before!) ? before : null });
  dirty.add(id); flush();
}

// ---- recording ----
let session: LiveSession | null = null, wake: WakeLockSentinel | null = null, fileCtrl: AbortController | null = null, recording = "";
export function pressKey() {
  if (state.mode === "idle") record();
  else if (state.mode === "live") stop();
  else if (state.mode === "paused") resume();
  else if (state.mode === "file") fileCtrl?.abort();
}
/** The small key beside it. */
export function pressSide() {
  if (state.mode === "live") pause();
  else if (state.mode === "paused" || state.mode === "resuming") stop();
}
const stayAwake = () => navigator.wakeLock?.request("screen").then(w => { if (state.mode === "live") { letSleep(); wake = w; } else w.release(); }).catch(() => {});
const letSleep = () => { wake?.release().catch(() => {}); wake = null; };
async function record() {
  set({ mode: "starting", done: false });
  const id = recording = begin(); recorded = 0;
  try {
    session = await engine.startLive({ ...engineChoice(), onEvent: e => onEvent(id, e) });
  } catch (err) { drop(id); return fail(err); }
  set({ mode: "live" }); stayAwake();
}
async function pause() {
  const id = recording;
  set({ mode: "pausing" });
  const seconds = await session!.pause().catch(() => null);
  if (seconds === null) return stop();  // it ended meanwhile
  recorded = seconds; setLevel(0); letSleep();
  patch(id, s => ({ seconds, open: [], tail: [], pauses: s.pauses?.at(-1) === seconds ? s.pauses : [...s.pauses ?? [], seconds] }));
  set({ mode: "paused" });
  dirty.add(id); flush();
}
async function resume() {
  const id = recording, mine = () => recording === id && state.mode === "resuming";
  set({ mode: "resuming", notice: null });
  try { await session!.resume(); }
  catch (err) {
    if (mine()) { set({ mode: "paused" }); notice(explain(err).replace("press Record", "press Resume"), { bad: true }); }
    return;
  }
  if (!mine()) return;
  patch(id, () => ({ seconds: null }));  // not known again until the next pause or the end
  dirty.add(id); flush();  // so that other tabs know too
  set({ mode: "live" }); stayAwake();
}
async function stop() {
  const id = recording;
  set({ mode: "stopping" });
  let more: Partial<Session> = {}, failed = true;  // then the recognizer never decides about its last guess, so it stays
  try {
    const { wav, seconds, ...end } = await session!.stop();
    failed = end.failed;
    more = { wav, seconds, url: URL.createObjectURL(wav) };
  } catch (err) { fail(err); }
  session = null; setLevel(0); letSleep();
  finish(id, more, failed);
}
addEventListener("beforeunload", ev => { if (state.mode !== "idle" || state.unsaved.length) ev.preventDefault(); });

// ---- files ----
export async function openFile(f: File | undefined) {
  if (!f) return;
  if (state.mode !== "idle") return notice("Finish the current transcription first, then open the file.");
  if (state.shell === "pending") return notice("Earshot is still getting ready. Open the file in a moment.");
  if (!hasPack(state)) return notice("Download a language first, then open the file.");
  const ctrl = fileCtrl = new AbortController();
  set({ mode: "file", progress: 0, done: false });
  const id = begin({ file: f.name, url: URL.createObjectURL(f) });
  try {
    const { lang, seconds } = await engine.transcribeFile(f, { ...engineChoice(), signal: ctrl.signal, onEvent: e => onEvent(id, e) });
    finish(id, { lang, seconds });
  } catch (err) {
    const kept = hasWords(get(id));
    if (!ctrl.signal.aborted) fail(err); else if (kept) toast("Stopped. The text so far is kept.");
    if (kept) finish(id); else drop(id);
  }
}

// ---- playback: tap a word, or move with the arrow keys and press Enter ----
const player = new Audio();
const playingSession = () => state.sessions.find(s => s.url && s.url === player.src);
export function playFrom(s: Session, t: number | null = null) {
  const go = () => { if (t !== null) player.currentTime = t; player.play().catch(cannotPlay); };
  if (player.src === s.url) return go();
  player.src = s.url!; player.load();  // Safari allows the later play() only if the press itself touched the player
  if (t === null) go(); else player.addEventListener("loadedmetadata", go, { once: true });
}
const cannotPlay = (err?: any) => { if (err?.name !== "AbortError" && playingSession()) notice("This file can be transcribed but not played in this browser."); };
export const togglePlay = (s: Session) => state.playing === s.id ? player.pause() : playFrom(s);
player.onerror = () => cannotPlay();
player.onplay = player.onpause = player.onended = () => set({ playing: player.paused ? null : playingSession()?.id ?? null });
// The lit word is set directly: it moves several times a second and React has nothing else to change.
player.ontimeupdate = () => {
  document.querySelector(".w[data-now]")?.removeAttribute("data-now");
  const s = playingSession();
  if (!s || player.ended) return;
  const words = wordsOf(s); let i = -1;
  while (i + 1 < words.length && words[i + 1].start <= player.currentTime) i++;
  document.querySelector(`[data-session="${s.id}"] .w[data-i="${i}"]`)?.setAttribute("data-now", "");
};

// ---- dates and lengths ----
// In the language of the interface, with the 12 or 24 hours of the device.
const { hourCycle } = new Intl.DateTimeFormat(undefined, { hour: "numeric" }).resolvedOptions();
const format = (at: number, o: Intl.DateTimeFormatOptions) => new Date(at).toLocaleString("en", o);
const time = (at: number) => format(at, { hour: "numeric", minute: "2-digit", hourCycle });
const daysAgo = (at: number) => Math.round((new Date().setHours(0, 0, 0, 0) - new Date(at).setHours(0, 0, 0, 0)) / 864e5);
/** The group in the list: Today, Yesterday, the days of this week, then months. */
export function dayName(at: number) {
  const ago = daysAgo(at);
  return ago <= 0 ? "Today" : ago === 1 ? "Yesterday" : ago < 7 ? format(at, { weekday: "long" }) : format(at, { month: "long", year: "numeric" });
}
export const when = (at: number) => `${daysAgo(at) < 2 ? dayName(at) : format(at, { month: "short", day: "numeric", year: "numeric" })}, ${time(at)}`;
/** Beside its row: the time within a week, the date after that, as the group no longer tells the day. */
export const rowTime = (at: number) => daysAgo(at) < 7 ? time(at) : format(at, { month: "short", day: "numeric" });
/** Like a clock: 1:05. */
export const clock = (seconds: number) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;
/** In words, so that nobody takes it for a time of day. */
export function length(seconds: number) {
  const t = Math.round(seconds), h = Math.floor(t / 3600), m = Math.floor(t % 3600 / 60);
  return h ? `${h} h${m ? ` ${m} min` : ""}` : m ? `${m} min` : `${Math.max(1, t)} s`;
}

// ---- text actions ----
const stamp = (at: number) => { const d = new Date(at), p = (n: number) => String(n).padStart(2, "0"); return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}`; };
const fileName = (s: Session) => (s.title || s.file?.replace(/\.[^.]*$/, "") || `earshot-${stamp(s.at)}`).replace(/[\\/:*?"<>|\p{Cc}]/gu, "-").slice(0, 100);
function download(blob: Blob, name: string) {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob); a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000);
}
const downloadText = (text: string, name: string) => download(new Blob([text + "\n"], { type: "text/plain;charset=utf-8" }), `${name}.txt`);
export const saveWav = (s: Session) => download(s.wav!, `${fileName(s)}.wav`);
export const saveText = (s: Session) => downloadText(textOf(s), fileName(s));
export const saveAll = () => downloadText(state.sessions.filter(hasWords).map(s => `${nameOf(s)}\n${when(s.at)}\n\n${textOf(s)}`).join("\n\n\n"), `earshot-${stamp(Date.now())}`);
export async function copyText(s: Session) {
  try { await navigator.clipboard.writeText(textOf(s)); return true; }
  catch { notice("The browser blocked copying. Select the text and copy it by hand.", { bad: true }); return false; }
}
export const shareText = (s: Session) => navigator.share({ text: textOf(s) }).catch(err => { if (err.name !== "AbortError") fail(err); });

export const askDelete = (deleting: string[] | null) => set({ deleting });
let deleting = false;
export async function confirmDelete() {
  if (deleting) return;
  deleting = true;
  const asked = state.deleting!, wasOpen = state.open;
  let undoable: (() => void)[] = [];
  const over = () => { for (const free of undoable) free(); };
  try {
    const running = await recordedElsewhere();
    const old = state.sessions.filter(s => asked.includes(s.id) && !s.live && !running.includes(s.id)), ids = old.map(s => s.id);
    undoable = await Promise.all(ids.map(id => hold(UNDO + id)));
    await store.remove(ids);
    if (ids.includes(state.playing!)) player.pause();
    for (const id of ids) { dirty.delete(id); leftovers.delete(id); letGo(id); }
    set({ sessions: state.sessions.filter(s => !ids.includes(s.id)), open: ids.includes(state.open!) ? null : state.open, unsaved: state.unsaved.filter(id => !ids.includes(id)) });
    if (!old.length) return notice("This transcript is still being recorded in another tab.");
    toast(old.length === 1 ? "Transcript deleted." : `${old.length} transcripts deleted.`, async () => {
      set({ sessions: sorted([...old.filter(s => !get(s.id)), ...state.sessions]), ...(ids.includes(wasOpen!) && !state.open && { open: wasOpen }) });
      const texts = old.filter(hasWords);
      try { await store.restore(texts.map(s => toSave(s))); for (const s of texts) syncSession(s.id); }
      catch (err) { console.warn("undo:", err); for (const s of texts) patch(s.id, () => ({ stored: false })); set({ unsaved: [...new Set([...state.unsaved, ...texts.map(s => s.id)])] }); }
      over();
    }, () => { over(); for (const s of old) if (s.url) URL.revokeObjectURL(s.url); });
  } catch (err) {
    console.warn("delete:", err); over(); notDeleted(asked);
  } finally { deleting = false; set({ deleting: null }); }
}

// ---- start ----
export async function start() {
  const saved = await store.loadAll().catch(err => {
    console.warn("transcripts:", err);
    notice("The transcripts on this device could not be read. Reload the page to try again.", { bad: true });
    return store.legacy();
  });
  set({ sessions: sorted(saved.map(s => restore(s))) });
  try { const id = sessionStorage.getItem(OPEN); if (id && get(id)) set({ open: id }); } catch {}
  store.onRemote(ids => { for (const id of ids) syncSession(id); });
  store.onLeft(takeOver);
  store.allLeft().forEach(takeOver);
  watchOthers();
  try {
    await loadEngine();
    // Until this settles the page may still reload for the service worker, so nothing can be started before.
    engine.registerServiceWorker().then(() => set({ shell: "ready" }),
      err => { console.warn("offline shell:", err); set({ shell: "failed" }); });
    set({ packs: await engine.listPacks(), suggested: engine.suggestPack() });
    setChoice(read(LANG) || "auto");
    new BroadcastChannel("tinyasr-packs").onmessage = ev => { if (ev.data?.type === "packs") refreshPacks(); };
    document.addEventListener("visibilitychange", () => { if (!document.hidden) { refreshPacks(); if (state.unsaved.length) flush(); } });
    set({ phase: "ready" });
  } catch (err) {
    console.warn("start:", err);
    set({ phase: "failed", shell: "failed" });  // the stored transcripts can still be read
    return notice("Earshot could not start. Check the connection, then try again.", { bad: true, action: "Try again", run: () => location.reload() });
  }
  if (hasPack(state)) engine.init().catch(fail);
}
