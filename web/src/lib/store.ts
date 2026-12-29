// Transcripts in IndexedDB, one record per session, so tabs never overwrite each other's work. Text only.
import type { Word } from "./engine";

export type Saved = { id: string; at: number; lang: string | null; title: string | null; words: Word[] };
const LEGACY = "earshot.transcripts";  // until now: every session in one localStorage value

const text = (v: unknown) => typeof v === "string" ? v : null;
function clean(s: any, id: string): Saved | null {
  const words = Array.isArray(s?.words) ? s.words.filter((w: any) => typeof w?.text === "string") : [];
  return words.length ? { id, at: +s.at || 0, lang: text(s.lang), title: text(s.title), words } : null;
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
  const on = db ?? await open();  // no wait once open: a save from pagehide must start at once
  return new Promise((resolve, reject) => {
    const tx = on.transaction("sessions", mode), req = work(tx.objectStore("sessions"));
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
export const load = (id: string) => run<Saved | undefined>("readonly", s => s.get(id));
export async function put(s: Saved) { await run("readwrite", o => { o.put(s); }); channel.postMessage([s.id]); }
export async function remove(ids: string[]) { await run("readwrite", o => { for (const id of ids) o.delete(id); }); channel.postMessage(ids); }
