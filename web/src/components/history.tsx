import { useDeferredValue, useRef, useState, type FocusEvent, type KeyboardEvent, type ReactNode } from "react";
import { AudioLinesIcon, CopyIcon, DownloadIcon, EllipsisIcon, FileAudioIcon, MicIcon, PencilIcon, Trash2Icon } from "lucide-react";
import { AlertDialog } from "radix-ui";
import { Button } from "@/components/ui/button";
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from "@/components/ui/dropdown-menu";
import { Input } from "@/components/ui/input";
import { askDelete, autoName, confirmDelete, copyText, dayName, hasWords, isLive, length, nameOf, openSheet, plain, rename, rowTime, saveAll, saveText, saveWav, show, useApp, wordsOf, type Session } from "@/lib/app";
import { fold, htmlLang, langName } from "@/lib/engine";
import { cn } from "@/lib/utils";

/** The list of all transcripts, newest first. */
export function History() {
  const sessions = useApp(s => s.sessions), [query, setQuery] = useState(""), q = fold(useDeferredValue(query));
  const shown = sessions.filter(s => !q || fold(nameOf(s)).includes(q) || searchable(s).includes(q)).reverse();
  const days: { name: string; list: Session[] }[] = [];
  for (const s of shown) {
    const name = dayName(s.at);
    if (days.at(-1)?.name === name) days.at(-1)!.list.push(s); else days.push({ name, list: [s] });
  }
  const elsewhere = useApp(s => s.elsewhere), finished = sessions.filter(s => !s.live && !elsewhere.includes(s.id));
  return (
    <div id="history" className="flex min-h-0 flex-1 flex-col">
      <div className="px-5 pt-3 pb-1">
        <Input id="find" type="search" aria-label="Search transcripts" placeholder="Search transcripts" autoComplete="off" value={query} onChange={e => setQuery(e.target.value)} />
      </div>
      <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-3 pb-24">
        {days.map(d => (
          <section key={d.name} aria-label={d.name}>
            <h3 className="px-3 pt-4 pb-1 text-sm font-semibold text-muted-foreground">{d.name}</h3>
            <ul>{d.list.map(s => <Row key={s.id} s={s} />)}</ul>
          </section>
        ))}
        {!shown.length && <p role="status" className="px-6 pt-10 text-center text-muted-foreground">{q ? "Nothing matches." : "Your recordings and files will be listed here."}</p>}
        {finished.length > 1 && !q && (
          <div className="mt-4 flex justify-center text-muted-foreground">
            <Button variant="ghost" id="save-all" onClick={saveAll}>Save all as text</Button>
            <Button variant="ghost" id="delete-all" onClick={() => askDelete(finished.map(s => s.id))}>Delete all</Button>
          </div>
        )}
      </div>
    </div>
  );
}

const texts = new WeakMap<Session["batches"], string>();  // folded once, not at every letter typed
function searchable(s: Session) {
  let t = texts.get(s.batches);
  if (t === undefined) texts.set(s.batches, t = fold(plain(wordsOf(s))));
  return t;
}

function Row({ s }: { s: Session }) {
  const open = useApp(x => x.open === s.id), busy = useApp(x => x.mode !== "idle"), live = useApp(isLive(s)), paused = useApp(x => s.live && (x.mode === "paused" || x.mode === "resuming")), [editing, edit] = useState(false);
  const Icon = s.file ? FileAudioIcon : MicIcon, Body = editing ? "div" : "button";
  return (
    <li data-session={s.id} className={cn("flex items-start rounded-xl", open ? "bg-accent" : "hover:bg-accent/50")}>
      <Body {...(!editing && { type: "button", disabled: busy, "aria-current": open || undefined, onClick: () => { show(s.id); openSheet(null); } })}
        className="flex min-w-0 flex-1 gap-3 rounded-xl py-2.5 pl-3 text-start outline-none focus-visible:ring-[3px] focus-visible:ring-ring">
        <Icon className="mt-0.5 size-5 shrink-0 text-string" aria-hidden="true" />
        <span className="min-w-0 flex-1">
          <span className="flex items-baseline gap-3 leading-6">
            {editing ? <Rename s={s} done={() => edit(false)} /> : <bdi className="name min-w-0 flex-1 truncate text-left font-semibold">{nameOf(s)}</bdi>}
            <span className="shrink-0 text-sm text-muted-foreground tabular-nums">{rowTime(s.at)}</span>
          </span>
          <span className="flex gap-3 text-sm text-muted-foreground tabular-nums">
            {live ? <span className="font-semibold text-destructive">{s.file ? "Transcribing" : paused ? "Paused" : "Recording"}</span> : s.seconds && <span className="shrink-0">{length(s.seconds)}</span>}
            {s.lang && <bdi className="truncate" lang={htmlLang(s.lang)}>{langName(s.lang)}</bdi>}
          </span>
          {!s.live && <span dir="auto" className="block truncate text-[0.9375rem] text-muted-foreground" lang={hasWords(s) && s.lang ? htmlLang(s.lang) : undefined}>
            {plain(s.batches[0]?.slice(0, 30) ?? []).replace(/\s+/g, " ") || "No speech recognized."}</span>}
        </span>
      </Body>
      <More s={s} onRename={() => edit(true)} copy className="mt-0.5" />
    </li>
  );
}

/** One menu for a transcript, in the list and on its page. */
export function More({ s, onRename, copy, className }: { s: Session; onRename(): void; copy?: boolean; className?: string }) {
  const renames = useRef(false), some = hasWords(s), live = useApp(isLive(s));
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button variant="ghost" size="icon" data-more={s.id} className={cn("text-muted-foreground", className)} aria-label={`More actions for ${nameOf(s)}`}><EllipsisIcon className="size-5" /></Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" onCloseAutoFocus={e => { if (renames.current) e.preventDefault(); renames.current = false; }}>
        <DropdownMenuItem onSelect={() => { renames.current = true; onRename(); }}><PencilIcon />Rename</DropdownMenuItem>
        {copy && <DropdownMenuItem disabled={!some} onSelect={() => copyText(s)}><CopyIcon />Copy text</DropdownMenuItem>}
        <DropdownMenuItem disabled={!some} onSelect={() => saveText(s)}><DownloadIcon />Save text</DropdownMenuItem>
        {s.wav && <DropdownMenuItem onSelect={() => saveWav(s)}><AudioLinesIcon />Save recording</DropdownMenuItem>}
        <DropdownMenuItem disabled={live} className="text-destructive focus:text-destructive [&_svg]:text-destructive" onSelect={() => askDelete([s.id])}><Trash2Icon />Delete</DropdownMenuItem>
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

/** In the place of the name, in its font. Enter or a click elsewhere saves, Escape restores, empty gives the automatic name back. */
export function Rename({ s, done, className }: { s: Session; done(): void; className?: string }) {
  const [name, setName] = useState(nameOf(s)), dropped = useRef(false), byKey = useRef(false);
  function keys(ev: KeyboardEvent<HTMLInputElement>) {
    if (ev.nativeEvent.isComposing) return;
    if (ev.key === "Escape") dropped.current = true;
    if (ev.key === "Escape" || ev.key === "Enter") { byKey.current = true; ev.currentTarget.blur(); }
  }
  function leave(ev: FocusEvent<HTMLInputElement>) {
    const place = ev.target.closest("[data-session]");
    if (!dropped.current) rename(s.id, name);
    done();
    if (byKey.current) setTimeout(() => place?.querySelector<HTMLElement>("#title, [data-more]")?.focus());  // once the name is back
  }
  return (
    <input data-rename="" aria-label="Name" dir="auto" autoFocus autoComplete="off" enterKeyHint="done" placeholder={autoName(s)} value={name} onChange={e => setName(e.target.value)}
      onFocus={e => e.target.select()} onKeyDown={keys} onBlur={leave}
      className={cn("-mx-1 min-w-0 flex-1 rounded-md bg-card px-1 font-semibold outline-none ring-2 ring-string placeholder:text-muted-foreground", className)} />
  );
}

/** The question before deleting, over the page or the list. */
export function DeleteQuestion() {
  const ids = useApp(s => s.deleting), sessions = useApp(s => s.sessions), cancel = () => askDelete(null);
  const asked = sessions.filter(s => ids?.includes(s.id)), one = asked.length === 1 ? asked[0] : undefined;
  const last = useRef<{ ids: string[]; text: ReactNode }>(null), sound = asked.some(s => s.wav);
  if (asked.length) last.current = { ids: ids!, text: <>
    <AlertDialog.Title className="text-xl font-semibold tracking-tight">{one ? "Delete this transcript?" : `Delete all ${asked.length} transcripts?`}</AlertDialog.Title>
    {one && <p className="mt-2 line-clamp-2 font-semibold"><bdi>{nameOf(one)}</bdi></p>}
    <AlertDialog.Description className="mt-2 text-muted-foreground">{one ? (sound ? "Its text and recording will be deleted." : "Its text will be deleted.") : sound ? "All texts and recordings will be deleted." : "All texts will be deleted."}</AlertDialog.Description>
  </> };
  return (
    <AlertDialog.Root open={asked.length > 0} onOpenChange={o => { if (!o) cancel(); }}>
      <AlertDialog.Portal>
        <div data-overlay="" aria-hidden="true" onClick={cancel} className="pointer-events-auto fixed inset-0 z-[60] touch-none bg-[#03100e]/45 dark:bg-[#020807]/65" />
        <AlertDialog.Content id="ask" className="fixed inset-x-4 top-1/2 z-[60] mx-auto max-w-sm -translate-y-1/2 rounded-[1.75rem] bg-card p-6 text-card-foreground shadow-[0_24px_80px_-12px_rgb(0_30_26/0.5)] outline-none"
          onCloseAutoFocus={e => {  // the menu that asked is closed, and its row may be gone
            e.preventDefault();
            const id = last.current!.ids[0], back = document.querySelector<HTMLElement>(`[role=dialog] [data-more="${id}"]`) || document.querySelector<HTMLElement>(`main [data-more="${id}"]`);
            (back || document.querySelector<HTMLElement>("[role=dialog]") || document.getElementById("main"))?.focus({ preventScroll: true });
          }}>
          {last.current?.text}
          <div className="mt-6 flex justify-end gap-2">
            <AlertDialog.Cancel asChild><Button variant="secondary">Cancel</Button></AlertDialog.Cancel>
            <Button id="confirm-delete" className="bg-destructive text-background hover:bg-destructive/90" onClick={confirmDelete}>Delete</Button>
          </div>
        </AlertDialog.Content>
      </AlertDialog.Portal>
    </AlertDialog.Root>
  );
}
