import { useEffect, useState, type ReactNode } from "react";
import { About } from "@/components/about";
import { Languages } from "@/components/languages";
import { Button } from "@/components/ui/button";
import { Choice, ChoiceItem, Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/segments";
import { installApp, needsIOSHint, openSheet, setLook, useApp, type Look, type Panel } from "@/lib/app";
import { engine, mb } from "@/lib/engine";

const page = "min-h-0 flex-1 overflow-y-auto overscroll-contain px-6 pt-5 pb-[max(1.5rem,env(safe-area-inset-bottom))] outline-none";

export function Settings({ page: value }: { page: Panel }) {
  return (
    <Tabs value={value} onValueChange={v => openSheet(v as Panel)} className="flex min-h-0 flex-1 flex-col">
      <TabsList aria-label="Settings" className="mx-5 mt-3">
        <TabsTrigger value="general">General</TabsTrigger>
        <TabsTrigger value="languages" disabled={useApp(s => s.phase !== "ready")}>Languages</TabsTrigger>
        <TabsTrigger value="about">About</TabsTrigger>
      </TabsList>
      <TabsContent value="general" className={page}><General /></TabsContent>
      <TabsContent value="languages" className="flex min-h-0 flex-1 flex-col outline-none"><Languages /></TabsContent>
      <TabsContent value="about" className={page}><About /></TabsContent>
    </Tabs>
  );
}

function General() {
  const look = useApp(s => s.look), canInstall = useApp(s => s.canInstall);
  return (
    <div className="grid gap-7">
      <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
        <h3 id="look" className="font-semibold">Appearance</h3>
        <Choice aria-labelledby="look" value={look} onValueChange={v => setLook(v as Look)}>
          <ChoiceItem value="system">System</ChoiceItem><ChoiceItem value="light">Light</ChoiceItem><ChoiceItem value="dark">Dark</ChoiceItem>
        </Choice>
      </div>
      {canInstall && <Setting title="Install as an app" action={<Button id="install" variant="secondary" onClick={installApp}>Install</Button>}>Opens in its own window, also offline.</Setting>}
      <Storage />
    </div>
  );
}

const Setting = ({ title, action, children }: { title: string; action?: ReactNode; children: ReactNode }) => (
  <div className="flex items-center gap-4">
    <div className="min-w-0 flex-1"><h3 className="font-semibold">{title}</h3><div className="mt-0.5 text-[0.9375rem] leading-relaxed text-muted-foreground">{children}</div></div>
    {action}
  </div>
);

function Storage() {
  const [info, setInfo] = useState<{ usage: number; quota: number; persisted: boolean } | null>(null), [declined, decline] = useState(false);
  const ready = useApp(s => s.phase === "ready"), load = () => engine.storageInfo().then(setInfo, () => {});
  useEffect(() => { if (ready) load(); }, [ready]);
  if (!info) return null;
  return (
    <Setting title="Storage" action={!info.persisted && !declined && !needsIOSHint &&
      <Button id="persist" variant="secondary" onClick={async () => { const ok = await engine.requestPersistence().catch(() => false); await load(); decline(!ok); }}>Protect</Button>}>
      <p id="storage" role="status">
        {mb(info.usage)} used of {info.quota >= 1e9 ? `${(info.quota / 1e9).toFixed(0)} GB` : mb(info.quota)}.{" "}
        {info.persisted ? "The browser will not clear it by itself."
          : needsIOSHint ? "Safari may clear languages and transcripts you have not used for a week. To prevent it, tap Share, then “Add to Home Screen”. The installed app keeps its own copy, so download the language there again."
          : declined ? "The browser declined for now. Installing the app usually allows it."
          : "The browser may clear languages and transcripts when space runs low."}
      </p>
    </Setting>
  );
}
