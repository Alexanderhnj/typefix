import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode, type RefObject } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { BookText, CircleHelp, EyeOff, Undo2, WandSparkles, ArrowRight, CaseSensitive, SpellCheck } from 'lucide-react';

/* ------------------------------------------------------------------ */
/* Hooks                                                               */
/* ------------------------------------------------------------------ */

export function useReducedMotion() {
  const [r, setR] = useState(false);
  useEffect(() => {
    const m = window.matchMedia('(prefers-reduced-motion: reduce)');
    setR(m.matches);
    const on = () => setR(m.matches);
    m.addEventListener('change', on);
    return () => m.removeEventListener('change', on);
  }, []);
  return r;
}

export function useInView<T extends Element>(ref: RefObject<T | null>, threshold = 0.35) {
  const [v, setV] = useState(false);
  useEffect(() => {
    if (!ref.current) return;
    const io = new IntersectionObserver(([e]) => setV(e.isIntersecting), { threshold });
    io.observe(ref.current);
    return () => io.disconnect();
  }, [ref, threshold]);
  return v;
}

/**
 * A looping clock in milliseconds that only runs while `active`.
 * Demos derive everything they show from this one number, so they are easy to pause and loop.
 * With reduced motion it parks on `still`.
 */
export function useClock(total: number, active: boolean, still = total * 0.8) {
  const reduce = useReducedMotion();
  const [t, setT] = useState(0);
  const acc = useRef(0);
  useEffect(() => {
    if (reduce) {
      setT(still);
      return;
    }
    if (!active) return;
    let raf = 0;
    let last = performance.now();
    let shown = -1;
    const tick = (now: number) => {
      acc.current = (acc.current + Math.min(now - last, 64)) % total;
      last = now;
      // About 40 updates a second is plenty for typing and keeps renders cheap.
      const q = Math.floor(acc.current / 25);
      if (q !== shown) {
        shown = q;
        setT(acc.current);
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [active, reduce, total, still]);
  return t;
}

/** Width and height of an element, kept up to date. */
export function useSize<T extends Element>(ref: RefObject<T | null>, w0: number, h0: number) {
  const [size, setSize] = useState({ w: w0, h: h0 });
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(([e]) => {
      const r = e.contentRect;
      setSize((s) => (Math.abs(s.w - r.width) < 0.5 && Math.abs(s.h - r.height) < 0.5 ? s : { w: r.width, h: r.height }));
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, [ref]);
  return size;
}

export type Box = { x: number; y: number; w: number; h: number };

/** Boxes of every element marked data-a="name" inside `root`, in unscaled points. */
export function useAnchors(root: RefObject<HTMLElement | null>, s: number, dep: unknown) {
  const [a, setA] = useState<Record<string, Box>>({});
  useLayoutEffect(() => {
    const measure = () => {
      const el = root.current;
      if (!el) return;
      const r0 = el.getBoundingClientRect();
      const out: Record<string, Box> = {};
      el.querySelectorAll<HTMLElement>('[data-a]').forEach((n) => {
        const r = n.getBoundingClientRect();
        out[n.dataset.a!] = { x: (r.left - r0.left) / s, y: (r.top - r0.top) / s, w: r.width / s, h: r.height / s };
      });
      setA((prev) => (JSON.stringify(prev) === JSON.stringify(out) ? prev : out));
    };
    measure();
    const t = setTimeout(measure, 420);
    return () => clearTimeout(t);
  }, [root, s, dep]);
  return a;
}

/* ------------------------------------------------------------------ */
/* Typing                                                              */
/* ------------------------------------------------------------------ */

export type Mode = 'plain' | 'typo' | 'suspect' | 'grammar' | 'fixed';

/**
 * One word as it is typed.
 * `kind` says what Typefix does once the word is finished:
 *  auto: fixed on the spot, typo: red wave, suspect: amber dots, grammar: yellow wave.
 * `fixAt` overrides when a typo/suspect word is fixed (ms on the demo's clock), e.g. after a pick in the card.
 */
export type Tok = { w: string; fix?: string; kind?: 'auto' | 'typo' | 'suspect' | 'grammar'; tail?: string; fixAt?: number; id?: string };

export type Planned = Tok & { start: number; wordEnd: number; end: number; markAt: number };

// Small fixed jitter so typing feels human but replays the same way every loop.
const jit = (i: number) => ((Math.sin(i * 12.9898) * 43758.5453) % 1 + 1) % 1;

export function plan(toks: Tok[], from = 0, ms = 58): Planned[] {
  let t = from;
  let n = 0;
  return toks.map((tk) => {
    const tail = tk.tail ?? ' ';
    const start = t;
    for (let i = 0; i < tk.w.length; i++) t += ms * (0.7 + jit(n++) * 0.8);
    const wordEnd = t;
    for (let i = 0; i < tail.length; i++) t += ms * (tail[i] === ' ' ? 1.3 : 1);
    const end = t;
    return { ...tk, tail, start, wordEnd, end, markAt: wordEnd + 120 };
  });
}

export const planEnd = (p: Planned[]) => (p.length ? p[p.length - 1].end : 0);

/** How many characters of `len` are typed at time t, between `a` and `b`. */
const typed = (t: number, a: number, b: number, len: number) => (t <= a ? 0 : t >= b ? len : Math.max(0, Math.min(len, Math.floor(((t - a) / (b - a)) * len + 0.0001))));

export type WordView = { id: string; text: string; tail: string; mode: Mode; v: number; caret: boolean; visible: boolean };

export function view(p: Planned[], t: number): WordView[] {
  return p.map((tk, i) => {
    const id = tk.id ?? `${i}`;
    const nw = typed(t, tk.start, tk.wordEnd, tk.w.length);
    const nt = typed(t, tk.wordEnd, tk.end, tk.tail!.length);
    const current = t >= tk.start && t < tk.end;
    const last = i === p.length - 1;
    let text = tk.w.slice(0, nw);
    let mode: Mode = 'plain';
    let v = 0;
    if (t >= tk.markAt && tk.kind) {
      if (tk.kind === 'auto') {
        text = tk.fix ?? tk.w;
        mode = 'fixed';
        v = 1;
      } else {
        mode = tk.kind;
        if (tk.fixAt !== undefined && t >= tk.fixAt) {
          text = tk.fix ?? tk.w;
          mode = 'fixed';
          v = 1;
        }
      }
    }
    return {
      id,
      text,
      tail: tk.tail!.slice(0, nt),
      mode,
      v,
      caret: current || (last && t >= tk.end),
      visible: t >= tk.start,
    };
  });
}

/* ------------------------------------------------------------------ */
/* A word with Typefix's underlines                                    */
/* ------------------------------------------------------------------ */

const morph = {
  initial: { opacity: 0, filter: 'blur(5px)', y: 5, scale: 0.97 },
  animate: { opacity: 1, filter: 'blur(0px)', y: 0, scale: 1 },
  exit: { opacity: 0, filter: 'blur(5px)', y: -5, scale: 0.97 },
};

/**
 * A word that can morph into its fix. The box animates its width so the rest of the line glides
 * instead of jumping. `hot` gives it the tinted background the app shows while a card is open.
 */
export function Word({ text, mode = 'plain', v = 0, hot = false, a, glow = 0.5 }: { text: string; mode?: Mode; v?: number; hot?: boolean; a?: string; glow?: number }) {
  const meas = useRef<HTMLSpanElement>(null);
  const [w, setW] = useState<number | null>(null);
  const [moving, setMoving] = useState(false);
  const first = useRef(true);

  // While a word morphs into its fix, its width eases so the rest of the line glides instead of jumping.
  // While typing, the width follows each letter at once.
  useLayoutEffect(() => {
    if (first.current) { first.current = false; return; }
    setMoving(true);
    const id = setTimeout(() => setMoving(false), 560);
    return () => clearTimeout(id);
  }, [v]);
  useLayoutEffect(() => {
    // Layout width, unaffected by any scale() on a parent.
    if (meas.current) setW(parseFloat(getComputedStyle(meas.current).width) || meas.current.offsetWidth);
  }, [text]);

  return (
    <span className={`tw tw-${mode} ${hot ? 'hot' : ''} ${moving ? 'moving' : ''}`} data-a={a} style={w === null ? undefined : { width: w }}>
      <span ref={meas} className="tw-meas" aria-hidden="true">{text}</span>
      {w === null ? (
        <span className="tw-flow">{text}</span>
      ) : (
        <>
          <span className="tw-zw">{'\u200b'}</span>
          <AnimatePresence initial={false}>
            <motion.span key={v} className="tw-txt" {...morph} transition={{ duration: 0.34, ease: [0.22, 1, 0.36, 1] }}>
              {text}
            </motion.span>
          </AnimatePresence>
        </>
      )}
      <Under mode={mode} v={v} glow={glow} />
    </span>
  );
}

function Under({ mode, v, glow }: { mode: Mode; v: number; glow: number }) {
  return (
    <AnimatePresence initial={false}>
      {mode === 'typo' || mode === 'grammar' ? (
        <motion.span
          key={`w${mode}`}
          className={`ul ul-wave ${mode}`}
          initial={{ clipPath: 'inset(0 100% 0 0)' }}
          animate={{ clipPath: 'inset(0 0% 0 0)' }}
          exit={{ opacity: 0, transition: { duration: 0.2 } }}
          transition={{ duration: 0.42, ease: [0.3, 0.7, 0.3, 1] }}
        />
      ) : mode === 'suspect' ? (
        <motion.span
          key="dots"
          className="ul ul-dots"
          initial={{ clipPath: 'inset(0 100% 0 0)' }}
          animate={{ clipPath: 'inset(0 0% 0 0)' }}
          exit={{ opacity: 0, transition: { duration: 0.2 } }}
          transition={{ duration: 0.42, ease: [0.3, 0.7, 0.3, 1] }}
        />
      ) : mode === 'fixed' ? (
        <motion.span key={`f${v}`} className="ul-fix-wrap" initial={{ opacity: 1 }} exit={{ opacity: 0 }}>
          {(
            <motion.span
              className="ul-glow"
              initial={{ opacity: 0, scale: 0.9 }}
              animate={{ opacity: [0, 1, 1, glow], scale: 1 }}
              transition={{ duration: 1.6, times: [0, 0.12, 0.6, 1] }}
            />
          )}
          <motion.span
            className="ul ul-line"
            initial={{ scaleX: 0 }}
            animate={{ scaleX: 1 }}
            transition={{ duration: 0.45, ease: [0.22, 1, 0.36, 1], delay: 0.08 }}
          />
        </motion.span>
      ) : null}
    </AnimatePresence>
  );
}

export function Caret({ on = true }: { on?: boolean }) {
  return <span className={`tcaret ${on ? '' : 'off'}`} aria-hidden="true" />;
}

/** Renders a typed sentence from `view()`. `over` lets a demo change a word (e.g. hot or picked). */
export function Typed({ words, caret = true, over }: { words: WordView[]; caret?: boolean; over?: (w: WordView) => Partial<WordView> & { hot?: boolean } }) {
  return (
    <>
      {words.map((w0) => {
        if (!w0.visible) return null;
        const o = over ? over(w0) : {};
        const w = { ...w0, ...o };
        return (
          <span key={w.id} className="tw-unit">
            <Word text={w.text} mode={w.mode} v={w.v} hot={o.hot} a={w.id} />
            {w.tail}
            {caret && w.caret && <Caret />}
          </span>
        );
      })}
    </>
  );
}

/* ------------------------------------------------------------------ */
/* The app's glass cards                                               */
/* ------------------------------------------------------------------ */

const pop = {
  initial: { opacity: 0, scale: 0.92, y: -4 },
  animate: { opacity: 1, scale: 1, y: 0 },
  exit: { opacity: 0, scale: 0.96, y: -2, transition: { duration: 0.14 } },
  transition: { type: 'spring' as const, stiffness: 520, damping: 34 },
};

/** The card under an underlined word: fixes, Add to Dictionary, Ignore. */
export function SuggestCard({ kind = 'spelling', word, options, picked = -1, press = -1, style, a = 'chip' }: { kind?: 'spelling' | 'suspect' | 'grammar'; word: string; options: string[]; picked?: number; press?: number; style?: React.CSSProperties; a?: string }) {
  return (
    <motion.div className="tf-card" style={{ transformOrigin: 'top left', ...style }} {...pop}>
      <div className="tf-card-head">
        {kind === 'suspect' ? <CircleHelp /> : kind === 'grammar' ? <CaseSensitive /> : <SpellCheck />}
        <span>{kind === 'suspect' ? 'Did you mean' : kind === 'grammar' ? 'Grammar' : 'Spelling'}</span>
        <span className="sp" />
        <span className={`tf-card-word ${kind}`}>{word}</span>
      </div>
      <div className="tf-chips">
        {options.map((o, i) => (
          <motion.span
            key={o}
            data-a={`${a}-${i}`}
            className={`tf-chip ${i === 0 ? 'first' : ''} ${picked === i ? 'picked' : ''}`}
            animate={{ scale: press === i ? 0.93 : 1 }}
            transition={{ type: 'spring', stiffness: 600, damping: 26 }}
          >
            {o}
          </motion.span>
        ))}
      </div>
      <div className="tf-card-foot">
        <span><BookText /> Add to Dictionary</span>
        <span><EyeOff /> Ignore</span>
      </div>
    </motion.div>
  );
}

/** The card for a word Typefix fixed by itself: what it was, and Undo. */
export function FixedCard({ from, to, press, style }: { from: string; to: string; press?: 'undo' | 'keep'; style?: React.CSSProperties }) {
  return (
    <motion.div className="tf-card" style={{ transformOrigin: 'top left', ...style }} {...pop}>
      <div className="tf-card-head">
        <WandSparkles className="acc" />
        <span>Fixed automatically</span>
      </div>
      <div className="tf-fixrow">
        <s>{from}</s>
        <ArrowRight className="arr" />
        <b>{to}</b>
      </div>
      <div className="tf-card-foot">
        <motion.span data-a="undo" className={press === 'undo' ? 'pressed' : ''} animate={{ scale: press === 'undo' ? 0.94 : 1 }}>
          <Undo2 /> Undo
        </motion.span>
        <motion.span data-a="keep" className={press === 'keep' ? 'pressed' : ''} animate={{ scale: press === 'keep' ? 0.94 : 1 }}>
          <BookText /> Keep “{from}”
        </motion.span>
      </div>
    </motion.div>
  );
}

/** A macOS arrow pointer that glides between points. */
export function Cursor({ x, y, down = false, hidden = false, dur = 0.8 }: { x: number; y: number; down?: boolean; hidden?: boolean; dur?: number }) {
  return (
    <motion.div
      className="tf-cursor"
      initial={false}
      animate={{ x, y, opacity: hidden ? 0 : 1, scale: down ? 0.86 : 1 }}
      transition={{
        x: { duration: dur, ease: [0.45, 0.05, 0.2, 1] },
        y: { duration: dur, ease: [0.45, 0.05, 0.2, 1] },
        scale: { duration: 0.12 },
        opacity: { duration: 0.25 },
      }}
      aria-hidden="true"
    >
      <svg width="20" height="26" viewBox="0 0 20 26">
        <path d="M2 1.5v19.2l4.7-4.4 3.1 7.3 3.3-1.4-3.1-7.2h6.6L2 1.5Z" fill="#000" stroke="#fff" strokeWidth="1.5" strokeLinejoin="round" />
      </svg>
    </motion.div>
  );
}

/** A window from another app. */
export function Win({ title, children, className = '', bar, style }: { title?: string; children: ReactNode; className?: string; bar?: ReactNode; style?: React.CSSProperties }) {
  return (
    <div className={`tf-win ${className}`} style={style}>
      <div className="tf-win-bar">
        <i /><i /><i />
        {title && <span className="ttl">{title}</span>}
        {bar}
      </div>
      {children}
    </div>
  );
}

/**
 * Renders a demo at a fixed design size (`nw` wide) and scales it to fit its box,
 * so every demo looks the same on a phone and on a large screen.
 */
export function Stage({ nw, children, className = '', innerRef }: { nw: number; children: (s: number, nh: number) => ReactNode; className?: string; innerRef?: RefObject<HTMLDivElement | null> }) {
  const box = useRef<HTMLDivElement>(null);
  const { w, h } = useSize(box, nw, 360);
  const s = w / nw;
  const nh = h / s;
  return (
    <div className={`tf-stage ${className}`} ref={box}>
      <div ref={innerRef} style={{ width: nw, height: nh, transform: `scale(${s})`, transformOrigin: '0 0', position: 'absolute', left: 0, top: 0 }}>
        {children(s, nh)}
      </div>
    </div>
  );
}

/** Steps a value through `points` (ms) on the clock. Returns the index of the last point passed. */
export function at(t: number, points: number[]) {
  let i = -1;
  for (let k = 0; k < points.length; k++) if (t >= points[k]) i = k;
  return i;
}

export function useMemoPlan(toks: Tok[], from = 0, ms = 58) {
  // eslint-disable-next-line react-hooks/exhaustive-deps
  return useMemo(() => plan(toks, from, ms), []);
}
