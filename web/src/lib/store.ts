// Transcripts in IndexedDB, one record per session, so tabs never overwrite each other's work. Text only.
import type { Word } from "./engine";

export type Saved = {
  id: string; at: number; lang: string | null; words: Word[];
  title: string | null;    // the name the user gave
  file: string | null;     // the name of the audio file; null for a recording
  seconds: number | null;
  rev: number;             // grows with each snapshot of the text
  pauses?: number[];       // where the recording was paused, in recorded seconds
};
const LEGACY = "earshot.transcripts";  // before the database: every session in one localStorage value

const text = (v: unknown) => typeof v === "string" ? v : null;
function clean(s: any, id: string): Saved | null {
  const words = Array.isArray(s?.words) ? s.words.filter((w: any) => typeof w?.text === "string") : [];
  if (!words.length) return null;
  // The first version knew only `title`: the name of the file. Records still have it, so that version can read them.
  const [title, file] = "name" in s ? [s.name, s.file] : "file" in s ? [s.title, s.file] : [null, s.title];
  const pauses = Array.isArray(s.pauses) ? s.pauses.filter((p: unknown) => Number.isFinite(p)) : [];
  return { id, at: +s.at || 0, lang: text(s.lang), words, title: text(title), file: text(file), seconds: +s.seconds || null, rev: +s.rev || 0, ...(pauses.length && { pauses }) };
}
const record = ({ id, at, lang, words, title, file, seconds, rev, pauses }: Saved) => ({ id, at, lang, words, title: title ?? file, name: title, file, seconds, rev, ...(pauses && { pauses }) });
export function legacy(): Saved[] {
  try {
    return (JSON.parse(localStorage.getItem(LEGACY) || "[]") as unknown[])
      .map((s, i) => clean(s, `old-${String(i).padStart(5, "0")}`)).filter(s => s !== null);
  } catch { return []; }
}

let db: IDBDatabase | undefined, opening: Promise<IDBDatabase> | undefined;
const open = () => opening ||= new Promise<IDBDatabase>((resolve, reject) => {
  const req = indexedDB.open("earshot", 1);
  // creating the database and moving the old transcripts is one transaction: it happens once, whole, in one tab
  req.onupgradeneeded = () => { const s = req.result.createObjectStore("sessions", { keyPath: "id" }); for (const r of legacy()) s.put(r); };
  req.onsuccess = () => {
    db = req.result;
    db.onclose = () => { db = opening = undefined; };
    try { localStorage.removeItem(LEGACY); } catch {}
    resolve(db);
  };
  req.onerror = () => reject(req.error);
}).catch(err => { opening = undefined; throw err; });

/** One transaction: it happens whole or not at all, also when `work` throws. */
async function run<T>(mode: IDBTransactionMode, work: (s: IDBObjectStore) => IDBRequest<T> | void): Promise<T> {
  let tx: IDBTransaction;
  try { tx = (db ?? await open()).transaction("sessions", mode); }
  catch {  // Safari can drop the connection while the page is in the background
    db = opening = undefined;
    tx = (await open()).transaction("sessions", mode);
  }
  return new Promise((resolve, reject) => {
    let req: IDBRequest<T> | void;
    tx.oncomplete = () => resolve(req?.result as T);
    tx.onabort = () => reject(tx.error);
    try { req = work(tx.objectStore("sessions")); } catch (err) { reject(err); tx.abort(); }
  });
}

const channel = new BroadcastChannel("earshot.sessions");
/** Another tab changed these sessions, or began to record one; read them again. */
export const onRemote = (f: (ids: string[]) => void) => { channel.onmessage = ev => f(ev.data); };
export const tell = (ids: string[]) => channel.postMessage(ids);

export const loadAll = async () => (await run("readonly", s => s.getAll())).map(s => clean(s, s.id)).filter(s => s !== null);
export const load = async (id: string) => clean(await run("readonly", s => s.get(id)), id);

// No write puts a whole record from memory over a stored one. Each changes its own part of what is stored at that
// moment: text gives way only to a later snapshot of the text, and only rename() changes the name.
async function edit(list: { id: string }[], f: (was: Saved | null, i: number) => Saved | null) {
  await run("readwrite", o => list.forEach(({ id }, i) => {
    const req = o.get(id);
    req.onsuccess = () => { const now = f(clean(req.result, id), i); if (now) o.put(record(now)); };
  }));
  tell(list.map(s => s.id));
}
/** `create` only what was never stored, or is still being recorded: otherwise a missing record means it was deleted. */
export const save = (s: Saved, create: boolean) => edit([s], was => !was ? create ? s : null : s.rev > was.rev ? { ...s, title: was.title } : null);
export const rename = (id: string, title: string | null) => edit([{ id }], was => was && { ...was, title });
/** Undoes a deletion. What is there already stays. */
export const restore = (list: Saved[]) => edit(list, (was, i) => was ? null : list[i]);
export async function remove(ids: string[]) {
  await run("readwrite", o => { for (const id of ids) o.delete(id); });
  ids.forEach(forget);
  tell(ids);
}

// A page that closes cannot count on the database any more, but localStorage is written before the call returns. The
// snapshot left there goes through save() like any other, so it is harmless if it is old or read twice. It says whether
// the database had this transcript already, as far as the page knew.
const LEFT = "earshot.left:";
type Left = Saved & { stored: boolean };
export function leave(s: Left) { try { localStorage.setItem(LEFT + s.id, JSON.stringify(s)); return true; } catch { return false; } }
/** Whether a page that closes could leave something: localStorage may be blocked or full. */
export function canLeave() { try { localStorage.setItem("earshot.room", " ".repeat(1e5)); localStorage.removeItem("earshot.room"); return true; } catch { return false; } }
export function forget(id: string) { try { localStorage.removeItem(LEFT + id); } catch {} }
export function left(id: string): Left | null {
  try { const v = JSON.parse(localStorage.getItem(LEFT + id)!), s = clean(v, id); return s && { ...s, stored: v.stored === true }; } catch { return null; }
}
export function allLeft() { try { return Object.keys(localStorage).filter(k => k.startsWith(LEFT)).map(k => k.slice(LEFT.length)); } catch { return []; } }
export const onLeft = (f: (id: string) => void) => addEventListener("storage", ev => { if (ev.newValue && ev.key?.startsWith(LEFT)) f(ev.key.slice(LEFT.length)); });
export async function recover(id: string) {
  if (!localStorage.getItem(LEFT + id)) return;  // another tab was first; what became of it is in the database
  const s = left(id);
  if (s) await save(s, !s.stored);
  forget(id);
}
