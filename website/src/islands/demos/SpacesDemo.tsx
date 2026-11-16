import { useRef } from 'react';
import { motion } from 'motion/react';
import { Stage, useClock, useInView, at } from '../kit';

// Words that ran together, and where the space goes.
const LINES = [
  { pre: 'Thanks', a: 'for', b: 'the', post: 'help!' },
  { pre: 'Most', a: 'of', b: 'the', post: 'time.' },
  { pre: 'See you', a: 'in', b: 'a', post: 'bit.' },
  { pre: 'Call me', a: 'when', b: 'you', post: 'land.' },
];
const STEP = 1800;
const END = LINES.length * STEP + 2200;

function Line({ l, local }: { l: (typeof LINES)[number]; local: number }) {
  // 0: shown joined, 1: red wave, 2: split apart
  const s = at(local, [0, 450, 1150]);
  const split = s >= 2;
  return (
    <motion.div className="sp-line" initial={{ opacity: 0, y: 18 }} animate={{ opacity: 1, y: 0 }} transition={{ type: 'spring', stiffness: 300, damping: 30 }}>
      <span>{l.pre} </span>
      <span className="sp-join">
        <span className="sp-a">
          {l.a}
          <motion.span className="sp-ul" initial={false} animate={{ scaleX: split ? 1 : 0 }} transition={{ duration: 0.45, delay: 0.1, ease: [0.22, 1, 0.36, 1] }} />
        </span>
        <motion.span className="sp-gap" initial={false} animate={{ width: split ? '0.3em' : '0em' }} transition={{ type: 'spring', stiffness: 380, damping: 24 }}>
          <motion.i initial={false} animate={{ scaleY: split ? 1 : 0, opacity: split ? [0, 1, 0] : 0 }} transition={{ duration: 0.9 }} />
        </motion.span>
        <span className="sp-b">
          {l.b}
          <motion.span className="sp-ul" initial={false} animate={{ scaleX: split ? 1 : 0 }} transition={{ duration: 0.45, delay: 0.18, ease: [0.22, 1, 0.36, 1] }} />
        </span>
        <motion.span className="ul ul-wave" initial={false} animate={{ clipPath: s >= 1 ? 'inset(0 0% 0 0)' : 'inset(0 100% 0 0)', opacity: split ? 0 : 1 }} transition={{ duration: 0.4 }} />
      </span>
      <span> {l.post}</span>
    </motion.div>
  );
}

export default function SpacesDemo() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(END, vis, END - 600);
  const shown = Math.min(LINES.length, Math.floor(t / STEP) + 1);
  const fade = t > END - 450;
  return (
    <div className="dm dm-white" ref={box} aria-hidden="true">
      <Stage nw={360}>
        {(_, nh) => (
          <motion.div style={{ top: Math.max(22, nh / 2 - 118) }} className="sp-list" animate={{ opacity: fade ? 0 : 1 }} transition={{ duration: 0.4 }}>
            {LINES.slice(0, shown).map((l, i) => (
              <Line key={i} l={l} local={t - i * STEP} />
            ))}
          </motion.div>
        )}
      </Stage>
    </div>
  );
}
