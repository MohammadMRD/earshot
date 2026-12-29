// After Text Morph from motion-primitives (MIT, motion-primitives.com): letters swap one after another. The original
// slides shared letters between places, which Motion measures against the page, so scrolling sent them flying inside
// the sticky dock. Here the old and the new word share one grid cell.
import { AnimatePresence, motion } from "motion/react";
import { cn } from "@/lib/utils";

export function TextMorph({ children, className }: { children: string; className?: string }) {
  return (
    <span className={cn("inline-grid justify-items-center whitespace-nowrap", className)}>
      <AnimatePresence initial={false}>
        <motion.span key={children} className="[grid-area:1/1]" initial="off" animate="on" exit="gone" transition={{ staggerChildren: 0.018 }} aria-label={children} role="text">
          {[...children].map((c, i) => (
            <motion.span key={i} aria-hidden="true" className="inline-block whitespace-pre" transition={{ type: "spring", stiffness: 420, damping: 26, mass: 0.4 }}
              variants={{ off: { opacity: 0, y: "0.5em" }, on: { opacity: 1, y: 0 }, gone: { opacity: 0, y: "-0.5em", transition: { duration: 0.1 } } }}>{c}</motion.span>
          ))}
        </motion.span>
      </AnimatePresence>
    </span>
  );
}
