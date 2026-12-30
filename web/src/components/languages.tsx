import { useEffect, useRef, useState } from "react";
import { ArrowDownToLineIcon } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Progress } from "@/components/ui/progress";
import { installPack, removePack, useApp } from "@/lib/app";
import { engine, fold, htmlLang, mb, nativeNames, type Pack } from "@/lib/engine";

export function Languages() {
  const packs = useApp(s => s.packs), [query, setQuery] = useState("");
  const q = fold(query);
  const shown = packs.filter(p => !q || fold([p.name, ...p.langs, ...p.langs.map(engine.langName)].join(" ")).includes(q));
  const here = shown.filter(p => p.installed), rest = shown.filter(p => !p.installed);
  const head = (text: string) => (
    <li key={text} className="px-3 pt-4 pb-1 text-sm font-semibold text-muted-foreground"><h3>{text}</h3></li>
  );
  const row = (p: Pack) => <Row key={p.file} p={p} />;
  return (
    <div id="packs" className="flex min-h-0 flex-1 flex-col">
      <div className="px-5 pt-3 pb-1">
        <Input id="search" type="search" aria-label="Search languages" placeholder="Search languages" autoComplete="off" spellCheck={false} value={query} onChange={e => setQuery(e.target.value)} />
      </div>
      {/* one flat list, so that a pack moves between the groups instead of being rebuilt */}
      <ul className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-3 pb-[max(1.5rem,env(safe-area-inset-bottom))]">
        {[...(here.length ? [head("On this device"), ...here.map(row)] : []), ...(rest.length ? [head("Available to download"), ...rest.map(row)] : [])]}
        {!shown.length && <li role="status" className="px-3 pt-8 text-center text-muted-foreground">No language matches. Try its English name.</li>}
      </ul>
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
    <li ref={row} className="pack px-3 py-2.5" data-file={p.file} onFocus={stay}>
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
      {st?.ctrl && <div className="flex items-center gap-3 pt-2 text-sm text-muted-foreground tabular-nums">
        <Progress value={(100 * st.done) / st.total} aria-label={`Downloading ${p.name}`} className="flex-1" />
        {!st.done ? "Connecting" : st.done >= st.total ? "Checking" : `${mb(st.done)} of ${mb(st.total)}`}
      </div>}
      {st?.error && <p role="alert" className={`pt-1 text-[0.9375rem] ${st.soft ? "text-muted-foreground" : "font-medium text-destructive"}`}>{st.error}</p>}
    </li>
  );
}
