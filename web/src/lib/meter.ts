// Live microphone level, read by the canvas once a frame. Kept outside React on purpose.
export const meter = { level: 0, pluck: 0 };
const wakers = new Set<() => void>();
export const onMeter = (f: () => void) => { wakers.add(f); return () => { wakers.delete(f); }; };
export function setLevel(v: number) { if (v !== meter.level) { meter.level = v; for (const w of wakers) w(); } }
/** One soft swing of the string: something just finished. */
export function pluck() { meter.pluck = 0.5; for (const w of wakers) w(); }
