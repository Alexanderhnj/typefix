import { useEffect, useState } from 'react';
import { Word, useReducedMotion } from './kit';
import './kit.css';

/** The headline's first word arrives misspelled, gets Typefix's red wave, then fixes itself. */
export default function HeroTitle() {
  const reduce = useReducedMotion();
  const [s, setS] = useState(0);
  useEffect(() => {
    if (reduce) {
      setS(2);
      return;
    }
    const a = setTimeout(() => setS(1), 900);
    const b = setTimeout(() => setS(2), 2100);
    return () => { clearTimeout(a); clearTimeout(b); };
  }, [reduce]);
  return (
    <h1 className="h-hero hero-title">
      <span className="sr-only">Typos fix themselves.</span>
      <span aria-hidden="true">
        <Word text={s < 2 ? 'Tpyos' : 'Typos'} mode={s === 0 ? 'plain' : s === 1 ? 'typo' : 'fixed'} v={s < 2 ? 0 : 1} glow={0} />
        {' '}fix themselves.
      </span>
    </h1>
  );
}
