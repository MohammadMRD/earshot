// Transcripts in IndexedDB, one record per session, so tabs never overwrite each other's work. Text only.
import type { Word } from "./engine";

export type Saved = {
  id: string; at: number; lang: string | null; words: Word[];
  title: string | null;    // the name the user gave
  file: string | null;     // the name of the audio file; null for a recording
  seconds: number | null;
};
const LEGACY = "earshot.transcripts";  // before the database: every session in one localStorage value

const text = (v: unknown) => typeof v === "string" ? v : null;
function clean(s: any, id: string): Saved | null {
  const words = Array.isArray(s?.words) ? s.words.filter((w: any) => typeof w?.text === "string") : [];
  if (!words.length) return null;
  // before transcripts could be renamed, `title` was the name of the file
  const named = "file" in s;
  return { id, at: +s.at || 0, lang: text(s.lang), words, title: named ? text(s.title) : null, file: text(named ? s.file : s.title), seconds: +s.seconds || null };
}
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

/** One transaction: it happens whole or not at all. `more` when `work` goes on after an answer. */
async function run<T>(mode: IDBTransactionMode, work: (s: IDBObjectStore) => IDBRequest<T> | void, more = false): Promise<T> {
  let tx: IDBTransaction;
  // no wait once open: a save from pagehide must start at once
  try { tx = (db ?? await open()).transaction("sessions", mode); }
  catch {  // Safari can drop the connection while the page is in the background
    db = opening = undefined;
    tx = (await open()).transaction("sessions", mode);
  }
  return new Promise((resolve, reject) => {
    const req = work(tx.objectStore("sessions"));
    tx.oncomplete = () => resolve(req?.result as T);
    tx.onabort = () => reject(tx.error);
    if (!more) tx.commit?.();
  });
}

const channel = new BroadcastChannel("earshot.sessions");
/** Another tab saved or deleted these sessions; read them again. */
export const onRemote = (f: (ids: string[]) => void) => { channel.onmessage = ev => f(ev.data); };

export const loadAll = async () => (await run("readonly", s => s.getAll())).map(s => clean(s, s.id)).filter(s => s !== null);
export const load = async (id: string) => clean(await run("readonly", s => s.get(id)), id);

// Several tabs change the same record: the one that records writes the text, any of them the name. So each write
// changes its own part of what is stored at that moment, never a whole record from memory.
function edit(o: IDBObjectStore, id: string, f: (was: Saved | null) => Saved | null) {
  const req = o.get(id);
  req.onsuccess = () => { const now = f(clean(req.result, id)); if (now) o.put(now); };
}
/** The text and all but the name, from the tab that recorded it. A page that is closing cannot wait for a read. */
export async function save(s: Saved, closing: boolean) {
  await run("readwrite", o => closing ? void o.put(s) : edit(o, s.id, was => was ? { ...s, title: was.title } : s), !closing);
  channel.postMessage([s.id]);
}
export async function rename(id: string, title: string | null) { await run("readwrite", o => edit(o, id, was => was && { ...was, title }), true); channel.postMessage([id]); }
/** Undoes a deletion. What is there already is newer and stays. */
export async function restore(list: Saved[]) {
  await run("readwrite", o => { for (const s of list) edit(o, s.id, was => was ? null : s); }, true);
  channel.postMessage(list.map(s => s.id));
}
export async function remove(ids: string[]) { await run("readwrite", o => { for (const id of ids) o.delete(id); }); channel.postMessage(ids); }
