import { useEffect, useRef } from "react";
import type { MotionValue } from "motion/react";
import { meter, onMeter } from "@/lib/meter";

export type StringMode = "idle" | "live" | "busy" | "progress";
type Props = { mode: StringMode; progress: number; energy: MotionValue<number>; className?: string };

const STRANDS = 5, SPEED = 340 /* px a second */, Q = (2 * Math.PI) / 170, STEP = 1 / 60, HIST = 240, KEY = 46;
const rgb = (hex: string) => [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16));

/**
 * The string through the record key. Flat and still when idle; while recording, the voice leaves the key and
 * travels to both edges; while the app works, small waves run inwards; for files and downloads it fills left to right.
 */
export function SoundString({ mode, progress, energy, className }: Props) {
  const ref = useRef<HTMLCanvasElement>(null);
  const live = useRef({ mode, progress, wake: () => {} });

  useEffect(() => {
    const c = ref.current!, g = c.getContext("2d")!, s = live.current;
    const still = matchMedia("(prefers-reduced-motion: reduce)"), dark = matchMedia("(prefers-color-scheme: dark)");
    const hist = new Float32Array(HIST);  // hist[0] is now
    let w = 0, h = 0, frame = 0, last = 0, t = 0, debt = 0, env = 0, swing = 0, busy = 0, mix = 0, shown = 0, fill = 0;
    let line = [0, 0, 0], voice = [0, 0, 0];

    const loud = () => hist.subarray(0, Math.ceil(w / 2 / SPEED / STEP) + 1).some(v => v > 0.004);  // the part in view
    function colors() {
      const css = getComputedStyle(c);
      line = rgb(css.getPropertyValue("--string").trim()); voice = rgb(css.getPropertyValue("--primary").trim());
    }
    function step() {  // fixed step: the same motion at 60 and 120 Hz
      t += STEP;
      if (meter.pluck) { swing = meter.pluck; meter.pluck = 0; }
      swing *= 0.95;
      const target = Math.max(swing, s.mode === "live" ? Math.min(1, Math.sqrt(meter.level) * 1.7) : 0);
      env += (target - env) * (target > env ? (swing > 0.02 ? 0.1 : 0.3) : 0.09);
      hist.copyWithin(1, 0); hist[0] = env;
      busy += ((s.mode === "busy" ? 1 : 0) - busy) * 0.08;
      mix += ((s.mode === "live" ? 1 : 0) - mix) * 0.08;
      fill += ((s.mode === "progress" ? 1 : 0) - fill) * 0.1;
      shown += (s.progress - shown) * 0.12;
      if (fill < 0.02 && s.mode !== "progress") shown = 0;
    }
    function draw() {
      const dpr = Math.min(2, devicePixelRatio || 1), mid = h / 2, cx = w / 2;
      g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, w, h);
      g.lineJoin = "round";
      const at = (k: number, a: number) => `rgba(${line.map((v, i) => Math.round(v + (voice[i] - v) * k)).join()},${a})`;
      const paint = (a: number) => {
        const p = g.createLinearGradient(0, 0, w, 0);
        p.addColorStop(0, at(0, 0)); p.addColorStop(0.1, at(0, a * 0.7)); p.addColorStop(0.5, at(mix, a)); p.addColorStop(0.9, at(0, a * 0.7)); p.addColorStop(1, at(0, 0));
        return p;
      };
      if (still.matches) {  // a plain level bar in place of the wave
        g.strokeStyle = paint(0.7); g.lineWidth = 1.5; g.beginPath(); g.moveTo(0, mid); g.lineTo(w, mid); g.stroke();
        if (env > 0.01) { g.lineWidth = 6; g.strokeStyle = at(1, 0.9); g.beginPath(); g.moveTo(cx - env * cx, mid); g.lineTo(cx + env * cx, mid); g.stroke(); }
      } else {
        const wavy = loud() || busy > 0.01;
        for (let k = 0; k < (wavy ? STRANDS : 1); k++) {
          const lean = wavy ? k - 2 : 0, side = lean / 2;
          g.strokeStyle = paint(wavy ? 0.95 - Math.abs(side) * 0.5 : 0.8); g.lineWidth = side ? 1.25 : 1.75;
          g.beginPath();
          for (let x = 0; x <= w + 3; x += 3) {
            const d = Math.abs(x - cx), dir = x < cx ? -1 : 1;
            const free = Math.min(1, Math.max(0, (d - KEY) / 70)), ease = free * free * (3 - 2 * free);
            const a = hist[Math.min(HIST - 1, Math.round(d / SPEED / STEP))] * ease * (1 - 0.3 * d / cx) * h * 0.44;
            const wave = Q * (d - SPEED * t);
            const y = a * (side * Math.sin(wave) + 0.55 * (1 - Math.abs(side)) * Math.sin(wave * 1.7 + 1)) +
              busy * ease * 7 * side * Math.sin(Q * 1.6 * (d + SPEED * 0.8 * t));
            if (x) g.lineTo(x, mid + dir * y); else g.moveTo(x, mid + dir * y);
          }
          g.stroke();
        }
      }
      if (fill > 0.01) {
        const from = w * 0.04, head = from + w * 0.92 * shown;
        g.strokeStyle = at(1, fill); g.lineWidth = 3; g.lineCap = "round"; g.beginPath();
        for (let x = from; x <= head; x += 3) {
          const y = still.matches ? 0 : 6 * Math.exp(-(((head - x) / 40) ** 2)) * Math.sin((x - t * 220) / 9) * Math.min(1, (head - x) / 14);
          if (x === from) g.moveTo(x, mid + y); else g.lineTo(x, mid + y);
        }
        g.stroke(); g.lineCap = "butt";
        g.fillStyle = at(1, fill); g.beginPath(); g.arc(head, mid, 4.5, 0, 7); g.fill();
      }
    }
    // Reduced motion: a level bar and a progress line, redrawn only when their length changes.
    let bar = "";
    function rest() {
      env = s.mode === "live" ? Math.min(1, Math.sqrt(meter.level) * 1.7) : 0;
      shown = s.progress; fill = s.mode === "progress" ? 1 : 0; meter.pluck = 0;
      const next = [Math.round(env * w / 2), Math.round(shown * w), s.mode].join();
      if (next !== bar) { bar = next; draw(); }
    }
    function tick(now: number) {
      frame = 0;
      if (still.matches) return rest();
      debt = Math.min(0.1, debt + (now - last) / 1000); last = now;
      while (debt >= STEP) { step(); debt -= STEP; }
      draw(); energy.set(env);
      const moving = s.mode !== "idle" || busy > 0.01 || mix > 0.01 || fill > 0.01 || swing > 0.01 || loud();
      if (moving) frame = requestAnimationFrame(tick);  // the browser pauses this while hidden
      else { hist.fill(0); env = swing = 0; energy.set(0); draw(); }
    }
    s.wake = () => { if (!frame) { last = performance.now(); frame = requestAnimationFrame(tick); } };
    const size = new ResizeObserver(() => {
      const dpr = Math.min(2, devicePixelRatio || 1);
      w = c.clientWidth; h = c.clientHeight; c.width = w * dpr; c.height = h * dpr; draw();
    });
    const theme = () => { colors(); draw(); };
    colors(); size.observe(c); dark.addEventListener("change", theme);
    const calm = () => { hist.fill(0); busy = mix = env = swing = 0; bar = ""; energy.set(0); s.wake(); };
    still.addEventListener("change", calm);
    const off = onMeter(() => s.wake());
    return () => { cancelAnimationFrame(frame); s.wake = () => {}; size.disconnect(); dark.removeEventListener("change", theme); still.removeEventListener("change", calm); off(); };
  }, [energy]);

  useEffect(() => { Object.assign(live.current, { mode, progress }); live.current.wake(); }, [mode, progress]);
  return <canvas ref={ref} aria-hidden="true" className={className} data-mode={mode} />;
}
