import { useRef } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { Check, TextCursorInput, SpellCheck } from 'lucide-react';
import { Stage, Typed, plan, planEnd, useClock, useInView, view, type Tok } from '../kit';

const TOKS: Tok[] = [
  { w: 'See' },
  { w: 'you' },
  { w: 'tomorow', fix: 'tomorrow', kind: 'auto' },
  { w: 'at' },
  { w: 'teh', fix: 'the', kind: 'auto' },
  { w: 'office.' },
  { w: 'Ill', fix: 'I’ll', kind: 'auto' },
  { w: 'bring' },
  { w: 'the' },
  { w: 'keys' },
  { w: 'adn', fix: 'and', kind: 'auto' },
  { w: 'coffee.', tail: '' },
];
const P = plan(TOKS, 700, 70);
const END = planEnd(P) + 2600;

function Num({ n }: { n: number }) {
  return (
    <span className="num">
      <AnimatePresence mode="popLayout" initial={false}>
        <motion.span key={n} initial={{ y: 12, opacity: 0, filter: 'blur(3px)' }} animate={{ y: 0, opacity: 1, filter: 'blur(0px)' }} exit={{ y: -12, opacity: 0, filter: 'blur(3px)' }} transition={{ type: 'spring', stiffness: 480, damping: 32 }}>
          {n}
        </motion.span>
      </AnimatePresence>
    </span>
  );
}

export default function AutoFixDemo() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(END, vis, END - 1000);
  const words = view(P, t);
  const done = words.filter((w) => w.visible && (w.tail.length > 0 || w.mode !== 'plain'));
  const fixed = words.filter((w) => w.mode === 'fixed').length;
  const fade = t > END - 500;

  return (
    <div className="dm" ref={box} aria-hidden="true">
      <div className="aurora soft"><i /><i /><i /><i /><i /></div>
      <Stage nw={360}>
        {() => (
          <>
            <div className="dm-note glass">
              <div className="dm-note-h">
                <span className="av">M</span>
                <span><b>Mia</b><small>iMessage</small></span>
              </div>
              <motion.p className="dm-big" animate={{ opacity: fade ? 0 : 1 }} transition={{ duration: 0.4 }}>
                <Typed words={words} />
              </motion.p>
            </div>
            <div className="dm-stats">
              <div className="tile glass"><TextCursorInput /><Num n={done.length} /><small>Checked</small></div>
              <div className="tile glass red"><SpellCheck /><Num n={fixed} /><small>Typos</small></div>
              <div className="tile glass green"><Check /><Num n={fixed} /><small>Fixed</small></div>
            </div>
          </>
        )}
      </Stage>
    </div>
  );
}
