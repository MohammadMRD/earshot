import { useSyncExternalStore } from "react";
import { engine, loadEngine, mb, type EngineEvent, type LiveSession, type Pack, type Word } from "./engine";
import { pluck, setLevel } from "./meter";
import * as store from "./store";

const LANG = "earshot.lang";

// ---- state ----
export type Install = { done: number; total: number; ctrl?: AbortController; error?: string; soft?: boolean };
export type Session = {
  id: string; at: number; lang: string | null; title: string | null;
  batches: Word[][];  // words as they were committed; a batch never changes, so its rendering is memoized
  open: Word[]; tail: Word[]; live: boolean;
  url?: string; wav?: Blob;  // in memory only
};
export type Mode = "idle" | "starting" | "live" | "stopping" | "file";
export type Notice = { id: number; text: string; bad?: boolean; action?: string; run?: () => void };
export type Toast = { id: number; text: string; undo?: () => void };
type State = {
  phase: "loading" | "ready" | "failed"; packs: Pack[]; shell: "pending" | "ready" | "failed"; suggested: string;
  installs: Record<string, Install>; choice: string; mode: Mode; done: boolean; startedAt: number; progress: number;
  sessions: Session[]; notice: Notice | null; toast: Toast | null; canInstall: boolean;
  sheet: "packs" | "about" | null; playing: string | null;
  run: number;        // counts recordings and files, so a press can tell which one it was meant for
  unsaved: string[];  // sessions the browser refused to store; kept trying
};
let state: State = {
  phase: "loading", packs: [], shell: "pending", suggested: "", installs: {}, choice: "auto", mode: "idle", done: false,
  startedAt: 0, progress: 0, sessions: [], notice: null, toast: null, canInstall: false, sheet: null, playing: null, run: 0, unsaved: [],
};
const listeners = new Set<() => void>();
const set = (patch: Partial<State>) => { state = { ...state, ...patch }; for (const l of listeners) l(); };
const subscribe = (l: () => void) => { listeners.add(l); return () => { listeners.delete(l); }; };
/** The selector must return a value that is stable while nothing changed. */
export const useApp = <T,>(pick: (s: State) => T) => useSyncExternalStore(subscribe, () => pick(state));

export const hasPack = (s: State) => s.packs.some(p => p.installed);
export const wordsOf = (s: Session) => s.batches.flat();
export const hasWords = (s: Session) => s.batches.length > 0;

const read = (k: string) => { try { return localStorage.getItem(k); } catch { return null; } };
const write = (k: string, v: string) => { try { localStorage.setItem(k, v); } catch {} };

// ---- messages ----
const ERRORS: Record<string, string> = {
  offline: "No connection. Connect to the internet for this one download, then try again.",
  quota: "Not enough storage on this device. Free some space or remove another language, then try again.",
  integrity: "The download arrived damaged, so it was discarded. Try again.",
  http: "The download server did not answer properly. Try again in a few minutes.",
  aborted: "Download cancelled.",
  "mic-denied": "Microphone access is blocked. Allow it for this site in your browser settings, then press Record.",
  "mic-missing": "No microphone found. Connect one, then press Record.",
  decode: "This file could not be read as audio. Try another format, such as MP3, M4A or WAV.",
  "no-pack": "No downloaded language fits. Open Languages and download one.",
};
const explain = (err: any) => ERRORS[err?.code] || `Something went wrong: ${err?.message || err}`;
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
export function openSheet(sheet: State["sheet"]) { if (sheet) opener = document.activeElement; set({ sheet }); }
/** Back to what opened the sheet. Safari does not focus a clicked button, and a notice is gone by now. */
export function focusOpener(sheet: "packs" | "about") {
  const to = opener instanceof HTMLElement && opener.isConnected && opener !== document.body ? opener : document.getElementById(`open-${sheet}`);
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
    toast(state.shell === "ready" ? `${pack.name} is ready for offline use.` : `${pack.name} is downloaded.`);
    engine.requestPersistence().catch(() => false);
    engine.init().catch(fail);
  } catch (err) {
    cancelAnimationFrame(queued);
    const soft = ctrl.signal.aborted;
    patchInstall(file, { done: 0, total, error: soft ? ERRORS.aborted : explain(err), soft });
  }
}
export async function removePack(file: string) {
  try { await engine.removePack(file); } catch (err) { patchInstall(file, { done: 0, total: 1, error: explain(err) }); }
  await refreshPacks();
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
const restore = (s: store.Saved): Session => ({ ...s, batches: split(s.words), open: [], tail: [], live: false });
const sorted = (list: Session[]) => list.sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : 1));

const dirty = new Set<string>();  // sessions that differ from their stored record
let saveTimer: ReturnType<typeof setTimeout> | undefined;
const saveSoon = (id: string) => { dirty.add(id); saveTimer ||= setTimeout(flush, 500); };
/** Writes each changed session on its own, so one that does not fit cannot hold back the others. */
export async function flush() {
  clearTimeout(saveTimer); saveTimer = undefined;
  const ids = [...dirty, ...state.unsaved.filter(id => !dirty.has(id))], failed = new Set<string>();
  dirty.clear();
  await Promise.all(ids.map(async id => {
    const s = get(id);
    try {
      if (s && hasWords(s)) await store.put({ id, at: s.at, lang: s.lang, title: s.title, words: wordsOf(s).map(({ text, start, join }) => ({ text, start, join })) });
      else await store.remove([id]);
    } catch (err) { console.warn("save:", err); failed.add(id); }
  }));
  const unsaved = [...state.unsaved.filter(id => !ids.includes(id)), ...failed].filter(id => { const s = get(id); return s && hasWords(s); });
  if (unsaved.length || state.unsaved.length) set({ unsaved });
}
addEventListener("pagehide", () => { if (dirty.size) flush(); });

const audio = new Map<string, Partial<Session>>();  // recordings of sessions another tab cleared, in case it undoes that
async function syncSession(id: string) {
  const saved = await store.load(id).catch(() => null), mine = get(id);
  if (saved === null || mine?.live || dirty.has(id)) return;  // this tab has the newer version
  if (!saved) {
    if (mine?.url) { audio.set(id, { url: mine.url, wav: mine.wav }); if (state.playing === id) player.pause(); }
    return set({ sessions: state.sessions.filter(s => s.id !== id) });
  }
  const s = { ...restore(saved), ...(mine ? { url: mine.url, wav: mine.wav } : audio.get(id)) };
  set({ sessions: sorted([...state.sessions.filter(s => s.id !== id), s]) });
}

function split(words: Word[], size = 200) {
  const out: Word[][] = [];
  for (let i = 0; i < words.length; i += size) out.push(words.slice(i, i + size));
  return out;
}
export const BREAK = /^\n+$/;
export const gap = (prev: Word | undefined, w: Word) => !prev || w.join || BREAK.test(w.text) || BREAK.test(prev.text) ? "" : " ";
export const plain = (words: Word[]) => words.map((w, i) => gap(words[i - 1], w) + w.text).join("");
const allText = () => state.sessions.filter(hasWords).map(s => plain(wordsOf(s))).join("\n\n");

const patch = (id: string, f: (s: Session) => Partial<Session>) =>
  set({ sessions: state.sessions.map(s => s.id === id ? { ...s, ...f(s) } : s) });
const get = (id: string) => state.sessions.find(s => s.id === id)!;

let lastLevel = 0;
function onEvent(id: string, e: EngineEvent) {
  const clear = { open: [], tail: [] };
  switch (e.type) {
    case "level": lastLevel = performance.now(); return setLevel(Math.min(1, Math.max(0, e.rms || 0)));
    case "progress": return set({ progress: e.done });
    case "error":
      // when the engine lost the microphone no more levels arrive: collect what was recorded
      if (state.mode === "live") setTimeout(() => { if (state.mode === "live" && get(id)?.live && performance.now() - lastLevel > 900) stop(); }, 1000);
      return notice(e.message, { bad: true });
    case "missing-pack": {
      const p = state.packs.find(p => p.file === e.file);
      return notice(`This sounds like ${engine.langName(e.lang)}, which is not downloaded yet.`,
        p && { action: `Download ${mb(p.bytes)}`, run: () => { openSheet("packs"); installPack(e.file); } });
    }
    case "lang": return patch(id, () => ({ lang: e.lang }));
    case "partial": return patch(id, () => ({ open: e.open || [], tail: e.tail || [] }));
    case "commit": patch(id, s => ({ batches: e.words.length ? [...s.batches, e.words] : s.batches, ...clear })); return saveSoon(id);
    case "replace": patch(id, () => ({ batches: split(e.words), ...clear })); return saveSoon(id);
    case "reset": patch(id, () => ({ batches: [], ...clear })); return saveSoon(id);
  }
}
function begin(more: Partial<Session> = {}) {
  player.pause();
  const { lang } = engineChoice();
  const s: Session = { id: crypto.randomUUID(), at: Date.now(), lang: lang === "auto" ? null : lang, title: null, batches: [], open: [], tail: [], live: true, ...more };
  set({ sessions: [...state.sessions, s], notice: null, run: state.run + 1 });
  return s.id;
}
let doneTimer: ReturnType<typeof setTimeout> | undefined;
function finish(id: string, more: Partial<Session> = {}) {
  patch(id, s => ({ live: false, open: [], tail: [], batches: split(wordsOf(s)), ...more }));
  dirty.add(id); flush();
  set({ mode: "idle", done: true }); pluck();
  clearTimeout(doneTimer); doneTimer = setTimeout(() => set({ done: false }), 1500);
}
function drop(id: string) {
  const s = get(id);
  if (s?.url) URL.revokeObjectURL(s.url);
  set({ sessions: state.sessions.filter(s => s.id !== id), mode: "idle" });
  dirty.add(id); flush();
}

// ---- recording ----
let session: LiveSession | null = null, wake: WakeLockSentinel | null = null, fileCtrl: AbortController | null = null, recording = "";
export function pressKey() {
  if (state.mode === "idle") record();
  else if (state.mode === "live") stop();
  else if (state.mode === "file") fileCtrl?.abort();
}
async function record() {
  set({ mode: "starting", done: false });
  const id = recording = begin();
  try {
    session = await engine.startLive({ ...engineChoice(), onEvent: e => onEvent(id, e) });
  } catch (err) { drop(id); return fail(err); }
  set({ mode: "live", startedAt: performance.now() });
  navigator.wakeLock?.request("screen").then(w => { if (state.mode === "live") wake = w; else w.release(); }).catch(() => {});
}
async function stop() {
  const id = recording;
  set({ mode: "stopping" });
  let more: Partial<Session> = {};
  try {
    const { wav } = await session!.stop();
    more = { wav, url: URL.createObjectURL(wav) };
  } catch (err) { fail(err); }
  session = null; setLevel(0); wake?.release().catch(() => {}); wake = null;
  finish(id, more);
}
addEventListener("beforeunload", ev => { if (state.mode === "live" || state.mode === "stopping" || state.unsaved.length) ev.preventDefault(); });

// ---- files ----
export async function openFile(f: File | undefined) {
  if (!f) return;
  if (state.mode !== "idle") return notice("Finish the current transcription first, then open the file.");
  if (state.shell === "pending") return notice("Earshot is still getting ready. Open the file in a moment.");
  if (!hasPack(state)) return notice("Download a language first, then open the file.");
  const ctrl = fileCtrl = new AbortController();
  set({ mode: "file", progress: 0, done: false });
  const id = begin({ title: f.name, url: URL.createObjectURL(f) });
  try {
    const r = await engine.transcribeFile(f, { ...engineChoice(), signal: ctrl.signal, onEvent: e => onEvent(id, e) });
    toast("Transcription finished.");
    finish(id, r?.lang ? { lang: r.lang } : {});
  } catch (err) {
    const kept = hasWords(get(id));
    if (ctrl.signal.aborted) toast(kept ? "Stopped. The text so far is kept." : "Transcription cancelled."); else fail(err);
    if (kept) finish(id); else drop(id);
  }
}

// ---- playback: tap a word, or move with the arrow keys and press Enter ----
const player = new Audio();
const playingSession = () => state.sessions.find(s => s.url && s.url === player.src);
export function playFrom(s: Session, t: number | null = null) {
  const go = () => { if (t !== null) player.currentTime = t; player.play().catch(cannotPlay); };
  if (player.src === s.url) return go();
  player.src = s.url!;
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

// ---- text actions ----
const stamp = (at: number) => { const d = new Date(at), p = (n: number) => String(n).padStart(2, "0"); return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}`; };
function download(blob: Blob, name: string) {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob); a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 60000);
}
export const saveWav = (s: Session) => download(s.wav!, `earshot-${stamp(s.at)}.wav`);
export const saveText = () => download(new Blob([allText() + "\n"], { type: "text/plain;charset=utf-8" }), `earshot-${stamp(Date.now())}.txt`);
export async function copyText() {
  try { await navigator.clipboard.writeText(allText()); return true; }
  catch { notice("The browser blocked copying. Select the text and copy it by hand.", { bad: true }); return false; }
}
export const shareText = () => navigator.share({ text: allText() }).catch(err => { if (err.name !== "AbortError") fail(err); });
export function clearAll() {
  const old = state.sessions;
  player.pause(); set({ sessions: [] });
  for (const s of old) dirty.add(s.id);
  flush();
  toast("Transcript cleared.",
    () => { set({ sessions: sorted([...old, ...state.sessions]) }); for (const s of old) dirty.add(s.id); flush(); },
    () => { for (const s of old) if (s.url) URL.revokeObjectURL(s.url); });
}

// ---- start ----
export async function start() {
  set({ sessions: sorted((await store.loadAll()).map(restore)) });
  store.onRemote(ids => { for (const id of ids) syncSession(id); });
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
  } catch (err) { set({ phase: "failed" }); return fail(err); }
  if (hasPack(state)) engine.init().catch(fail);
}
