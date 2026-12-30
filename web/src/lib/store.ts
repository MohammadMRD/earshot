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
function legacy(): Saved[] {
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

async function run<T>(mode: IDBTransactionMode, work: (s: IDBObjectStore) => IDBRequest<T> | void): Promise<T> {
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
    tx.commit?.();
  });
}

const channel = new BroadcastChannel("earshot.sessions");
/** Another tab saved or deleted these sessions; read them again. */
export const onRemote = (f: (ids: string[]) => void) => { channel.onmessage = ev => f(ev.data); };

export async function loadAll(): Promise<Saved[]> {
  try { return (await run("readonly", s => s.getAll())).map(s => clean(s, s.id)).filter(s => s !== null); }
  catch (err) { console.warn("transcripts:", err); return legacy(); }
}
export const load = async (id: string) => clean(await run("readonly", s => s.get(id)), id) ?? undefined;
export async function put(s: Saved) { await run("readwrite", o => { o.put(s); }); channel.postMessage([s.id]); }
export async function remove(ids: string[]) { await run("readwrite", o => { for (const id of ids) o.delete(id); }); channel.postMessage(ids); }
