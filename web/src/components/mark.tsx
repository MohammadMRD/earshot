/** The string through the key, as on the app icon. */
export const Mark = ({ className }: { className?: string }) => (
  <svg viewBox="0 0 40 24" fill="none" strokeWidth="1.8" strokeLinecap="round" className={className} aria-hidden="true">
    <path className="stroke-string" d="M1 12c2.500 0 2.500-5 5-5s2.500 10 5 10 2.500-5 4-5M39 12c-2.500 0-2.500 5-5 5s-2.500-10-5-10-2.500 5-4 5" />
    <circle className="fill-primary" cx="20" cy="12" r="6.500" />
  </svg>
);
