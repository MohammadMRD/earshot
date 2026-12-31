// engine.js, its workers and the wasm files are static files next to index.html, not bundled:
// they load each other by relative URL.
export type Pack = { file: string; name: string; langs: string[]; bytes: number; installed: boolean };
export type Word = { text: string; start: number; join?: boolean };
export type EngineEvent =
  | { type: "partial"; open?: Word[]; tail?: Word[] }
  | { type: "commit" | "replace"; words: Word[] }
  | { type: "reset" }
  | { type: "lang"; lang: string; p: number | null }
  | { type: "missing-pack"; lang: string; file: string }
  | { type: "level"; rms: number; seconds: number }
  | { type: "quiet"; on: boolean }
  | { type: "progress"; done: number }
  | { type: "error"; message: string };
type Choice = { file?: string; lang: string; onEvent(e: EngineEvent): void };
export type LiveSession = {
  stop(): Promise<{ wav: Blob; seconds: number; failed: boolean }>;
  pause(): Promise<number | null>;  // the seconds recorded so far; null when the recording ended instead
  resume(): Promise<void>;  // rejects when the microphone does not open: still paused then
};
export type Engine = {
  registerServiceWorker(): Promise<unknown>;
  listPacks(): Promise<Pack[]>;
  langName(code: string): string;
  suggestPack(): string;
  installPack(file: string, o: { onProgress(done: number, total?: number): void; signal: AbortSignal }): Promise<void>;
  removePack(file: string): Promise<void>;
  storageInfo(): Promise<{ usage: number; quota: number; persisted: boolean }>;
  requestPersistence(): Promise<boolean>;
  init(): Promise<unknown>;
  startLive(o: Choice): Promise<LiveSession>;
  transcribeFile(f: Blob, o: Choice & { signal: AbortSignal }): Promise<{ lang: string; seconds: number }>;
};

export let engine: Engine;
export async function loadEngine() {
  engine = await import(/* @vite-ignore */ new URL("engine.js", document.baseURI).href);
}

/** Transcripts are shown with their language also when the engine could not be loaded. */
export const langName = (code: string) => engine ? engine.langName(code) : new Intl.DisplayNames("en", { type: "language" }).of(htmlLang(code))!;

// ---- language tags ----
const TAGS: Record<string, string> = { "ku-Sorani": "ckb", "ku-Kurmanji": "kmr", "no-Bokmål": "nb", "no-Nynorsk": "nn", sr_latn: "sr-Latn", "uz-Latin-Russian": "uz-Latn" };
export function htmlLang(code: string) {
  if (TAGS[code]) return TAGS[code];
  try { return Intl.getCanonicalLocales(code)[0]; } catch { return code.split(/[-_]/)[0]; }
}
export const dirOf = (code: string | null) => !code ? "auto" : /^(ar|fa|he|ur|ckb)\b/.test(htmlLang(code)) ? "rtl" : "ltr";

/** Each language once: "العربية" stands for its dialects. */
export function nativeNames(p: Pack) {
  const seen = new Map<string, string>();
  for (const c of p.langs) {
    const n = engine.langName(c).replace(/\s*\(.*\)$/, "");
    if (!seen.has(n)) seen.set(n, c);
  }
  return [...seen].map(([name, code]) => ({ name, code }));
}
export const mb = (n: number) => `${(n / 1e6).toFixed(n < 1e8 ? 1 : 0)} MB`;
/** For searching: without case, accents, half-spaces, and the two ways to write some Persian letters. */
export const fold = (s: string) => s.trim().normalize("NFD").replace(/[\p{M}\u200c]/gu, "").replace(/ي|ى/g, "ی").replace(/ك/g, "ک").toLowerCase();
