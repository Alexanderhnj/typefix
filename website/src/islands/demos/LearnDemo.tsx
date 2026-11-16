import { useRef } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { BookText } from 'lucide-react';
import { Stage, Word, at, useClock, useInView } from '../kit';

// The same word, left as typed in three messages, becomes a word Typefix knows.
const MSGS = [
  { pre: 'Pushed the fix to ', post: '' },
  { pre: 'Is ', post: ' down again?' },
  { pre: 'Moving auth to ', post: ' today' },
];
const WORD = 'Supabase';
const STEP = 1500;
const T = { learn: MSGS.length * STEP + 300, end: MSGS.length * STEP + 3900 };

export default function LearnDemo() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(T.end, vis, T.learn + 1200);
  const n = Math.min(MSGS.length, Math.floor(t / STEP) + 1);
  const learned = t >= T.learn;
  const fade = t > T.end - 450;

  return (
    <div className="dm dm-white" ref={box} aria-hidden="true">
      <Stage nw={360}>
        {() => (
          <motion.div style={{ position: 'absolute', inset: 0 }} animate={{ opacity: fade ? 0 : 1 }} transition={{ duration: 0.4 }}>
            <div className="ln-chat">
              <AnimatePresence initial={false}>
                {MSGS.slice(0, n).map((m, i) => {
                  const local = t - i * STEP;
                  const waved = local > 500;
                  return (
                    <motion.div key={i} className="bubble" initial={{ opacity: 0, y: 20, scale: 0.9 }} animate={{ opacity: 1, y: 0, scale: 1 }} transition={{ type: 'spring', stiffness: 420, damping: 30 }} style={{ transformOrigin: 'bottom right' }}>
                      {m.pre}
                      <Word text={WORD} mode={learned ? 'plain' : waved ? 'typo' : 'plain'} />
                      {m.post}
                    </motion.div>
                  );
                })}
              </AnimatePresence>
              <div className="ln-count">
                {MSGS.map((_, i) => (
                  <motion.i key={i} initial={false} animate={{ scale: i < n && t - i * STEP > 700 ? 1 : 0.6, backgroundColor: i < n && t - i * STEP > 700 ? (learned ? '#34c759' : '#6661ff') : 'rgba(0,0,0,0.12)' }} transition={{ type: 'spring', stiffness: 500, damping: 26 }} />
                ))}
                <span>{learned ? 'Learned' : `Left as typed ${Math.min(n, MSGS.length)}×`}</span>
              </div>
            </div>

            <div className="ln-dict glass">
              <div className="h"><BookText /> Personal Dictionary</div>
              <div className="rows">
                <AnimatePresence initial={false}>
                  {learned && (
                    <motion.div key="new" className="r new" initial={{ opacity: 0, height: 0, y: -10 }} animate={{ opacity: 1, height: 34, y: 0 }} transition={{ type: 'spring', stiffness: 380, damping: 30 }}>
                      <span>{WORD}</span>
                      <em>learned</em>
                    </motion.div>
                  )}
                </AnimatePresence>
                <div className="r"><span>Kasia</span></div>
                <div className="r"><span>Hem</span></div>
              </div>
            </div>
          </motion.div>
        )}
      </Stage>
    </div>
  );
}
