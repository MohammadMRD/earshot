// shadcn/ui Sheet, with Motion springs in place of CSS keyframes: interruptible, and draggable on phones.
import type { ReactNode } from "react";
import { AnimatePresence, motion, useDragControls } from "motion/react";
import { XIcon } from "lucide-react";
import { Dialog } from "radix-ui";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";

const spring = { type: "spring", stiffness: 380, damping: 38, mass: 0.9 } as const;

export function Sheet({ open, onClose, onClosed, title, description, children, className }: {
  open: boolean; onClose(): void; onClosed(): void; title: string; description: string; children: ReactNode; className?: string;
}) {
  const wide = matchMedia("(min-width: 48rem)").matches, drag = useDragControls();
  const away = wide ? { x: "105%", y: 0 } : { x: 0, y: "105%" };
  return (
    <Dialog.Root open={open} onOpenChange={o => { if (!o) onClose(); }}>
      <AnimatePresence>
        {open && (
          <Dialog.Portal forceMount>
            {/* not Dialog.Overlay: its scroll lock injects a <style> element, which the content security policy forbids */}
            <motion.div data-overlay="" className="pointer-events-auto touch-none fixed inset-0 z-50 bg-[#03100e]/45 dark:bg-[#020807]/65" initial={{ opacity: 0 }} animate={{ opacity: 1 }} exit={{ opacity: 0 }} transition={{ duration: 0.25 }} />
            <Dialog.Content asChild forceMount onCloseAutoFocus={e => { e.preventDefault(); onClosed(); }}>
              <motion.div
                className={cn("fixed z-50 flex flex-col overflow-hidden bg-card text-card-foreground outline-none shadow-[0_24px_80px_-12px_rgb(0_30_26/0.5)]",
                  "inset-x-0 bottom-0 max-h-[92dvh] rounded-t-[1.75rem] md:inset-y-3 md:right-3 md:left-auto md:max-h-none md:w-[28rem] md:rounded-[1.75rem]", className)}
                initial={away} animate={{ x: 0, y: 0 }} exit={away} transition={spring}
                drag={wide ? false : "y"} dragControls={drag} dragListener={false} dragConstraints={{ top: 0, bottom: 0 }} dragElastic={{ top: 0, bottom: 1 }}
                onDragEnd={(_, i) => { if (i.offset.y > 140 || i.velocity.y > 500) onClose(); }}
              >
                <div className="touch-none md:touch-auto" onPointerDown={e => { if (!wide) drag.start(e); }}>
                  <div className="mx-auto mt-2.5 h-1 w-9 rounded-full bg-border md:hidden" />
                  <div className="flex items-center justify-between pt-3 pr-3 pl-6 md:pt-4">
                    <Dialog.Title className="text-2xl font-semibold tracking-tight">{title}</Dialog.Title>
                    <Dialog.Close asChild><Button variant="ghost" size="icon" aria-label={`Close ${title.toLowerCase()}`} onPointerDown={e => e.stopPropagation()}><XIcon className="size-5" /></Button></Dialog.Close>
                  </div>
                </div>
                <Dialog.Description className="sr-only">{description}</Dialog.Description>
                {children}
              </motion.div>
            </Dialog.Content>
          </Dialog.Portal>
        )}
      </AnimatePresence>
    </Dialog.Root>
  );
}
