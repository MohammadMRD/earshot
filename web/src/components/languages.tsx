import { useEffect, useRef, useState } from "react";
import { AnimatePresence, motion } from "motion/react";
import { ArrowDownToLineIcon, CheckIcon } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Progress } from "@/components/ui/progress";
import { installPack, removePack, useApp } from "@/lib/app";
import { engine, htmlLang, mb, nativeNames, type Pack } from "@/lib/engine";

const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
const spring = { type: "spring", stiffness: 420, damping: 36 } as const;

export default function Languages() {
  const packs = useApp(s => s.packs), [query, setQuery] = useState("");
  const q = fold(query.trim());
  const shown = packs.filter(p => !q || fold([p.name, ...p.langs, ...p.langs.map(engine.langName)].join(" ")).includes(q));
  const here = shown.filter(p => p.installed), rest = shown.filter(p => !p.installed);
  const head = (text: string) => (
    <motion.li key={text} layout="position" transition={spring} className="px-3 pt-5 pb-1.5 text-[0.9375rem] text-muted-foreground"><h3>{text}</h3></motion.li>
  );
  return (
    <div id="packs" className="flex min-h-0 flex-1 flex-col">
      <div className="px-5 pt-3 pb-2">
        <Input id="search" type="search" aria-label="Search languages" placeholder="Search languages" autoComplete="off" spellCheck={false} value={query} onChange={e => setQuery(e.target.value)} />
      </div>
      {/* one flat list, so that a pack moves between the groups instead of being rebuilt */}
      <motion.ul layoutScroll className="h-[70dvh] min-h-0 flex-1 overflow-y-auto overscroll-contain px-3 pb-6 md:h-auto">
        <AnimatePresence initial={false}>
          {here.length > 0 && head("On this device")}
          {here.map(p => <Row key={p.file} p={p} />)}
          {rest.length > 0 && head("Available to download")}
          {rest.map(p => <Row key={p.file} p={p} />)}
        </AnimatePresence>
        {!shown.length && <li role="status" className="px-3 pt-8 text-center text-muted-foreground">No language matches. Try its English name.</li>}
      </motion.ul>
      <Storage />
    </div>
  );
}

function Row({ p }: { p: Pack }) {
  const st = useApp(s => s.installs[p.file]), idle = useApp(s => s.mode === "idle");
  const [asking, ask] = useState(false), names = nativeNames(p), row = useRef<HTMLLIElement>(null), had = useRef(false);
  // keyboard focus stays on this pack when its button is replaced or the row moves
  useEffect(() => { if (had.current && document.activeElement === document.body) row.current?.querySelector("button")?.focus({ preventScroll: true }); had.current = false; });
  const act = (f: () => void) => () => { had.current = true; f(); };
  const stay = () => { had.current = true; };
  return (
    <motion.li ref={row} layout="position" transition={spring} initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0, transition: { duration: 0.1 } }}
      className="pack rounded-xl px-3 py-2.5" data-file={p.file} onFocus={stay}>
      <div className="flex items-center gap-3">
        <div className="min-w-0 flex-1">
          <p className="names text-[1.0625rem] leading-snug font-semibold">
            {names.map(({ name, code }, i) => <span key={code}>{i > 0 && ", "}<bdi lang={htmlLang(code)}>{name}</bdi></span>)}
          </p>
          <p className="sub text-sm text-muted-foreground">{p.name}{p.installed && `, ${mb(p.bytes)}`}</p>
        </div>
        {st?.ctrl ? <Button variant="secondary" data-act="main" aria-label={`Cancel: ${p.name}`} onClick={act(() => st.ctrl!.abort())}>Cancel</Button>
          : !p.installed ? <Button variant="secondary" data-act="main" aria-label={`Download: ${p.name}, ${mb(p.bytes)}`} onClick={act(() => installPack(p.file))} className="tabular-nums"><ArrowDownToLineIcon className="text-string" />{st?.error ? "Try again" : mb(p.bytes)}</Button>
          : asking ? <div className="flex gap-1">
              <Button variant="ghost" data-act="main" aria-label={`Keep: ${p.name}`} onClick={act(() => ask(false))}>Keep</Button>
              <Button data-act="remove" aria-label={`Remove: ${p.name}`} onClick={act(() => { ask(false); removePack(p.file); })}>Remove</Button>
            </div>
          : <Button variant="ghost" data-act="main" disabled={!idle} aria-label={`Remove: ${p.name}`} className="text-muted-foreground" onClick={act(() => ask(true))}>Remove</Button>}
      </div>
      {st?.ctrl && <motion.div initial={{ opacity: 0 }} animate={{ opacity: 1 }} className="flex items-center gap-3 pt-2 text-sm text-muted-foreground tabular-nums">
        <Progress value={(100 * st.done) / st.total} aria-label={`Downloading ${p.name}`} className="flex-1" />
        {!st.done ? "Connecting" : st.done >= st.total ? "Checking" : `${mb(st.done)} of ${mb(st.total)}`}
      </motion.div>}
      {st?.error && <p role="alert" className={`pt-1 text-[0.9375rem] ${st.soft ? "text-muted-foreground" : "font-medium text-destructive"}`}>{st.error}</p>}
    </motion.li>
  );
}

function Storage() {
  const packs = useApp(s => s.packs), [info, setInfo] = useState<{ usage: number; quota: number; persisted: boolean } | null>(), [declined, decline] = useState(false);
  const load = () => engine.storageInfo().then(setInfo, () => setInfo(null));
  useEffect(() => { load(); }, [packs]);
  return (
    <div className="flex flex-wrap items-center gap-x-3 gap-y-1 border-t px-6 pt-3 pb-[max(0.875rem,env(safe-area-inset-bottom))] text-sm text-muted-foreground">
      <p id="storage" role="status" className="min-w-0 flex-1 basis-52">
        {info === undefined ? "Checking storage" : info === null ? "Storage details are not available in this browser." : <>
          <span className="font-medium text-foreground tabular-nums">{mb(info.usage)}</span> used of {info.quota >= 1e9 ? `${(info.quota / 1e9).toFixed(0)} GB` : mb(info.quota)}.{" "}
          {info.persisted ? <><CheckIcon className="inline size-4 text-string" aria-hidden="true" /> Protected from automatic cleanup.</>
            : declined ? "The browser declined for now. Installing the app usually allows it." : "The browser may remove downloads when space runs low."}</>}
      </p>
      {info && !info.persisted && !declined && <Button id="persist" variant="secondary" onClick={async () => { const ok = await engine.requestPersistence().catch(() => false); await load(); decline(!ok); }}>Protect</Button>}
    </div>
  );
}
