import { useRef } from 'react';
import { motion } from 'motion/react';
import { Sparkles } from 'lucide-react';
import { Stage, Word, at, useClock, useInView } from '../kit';

// Spelling alone ranks "hate" first. Reading "I ___ a meeting at noon" puts "have" on top.
const CANDS = [
  { w: 'hate', a: 0.92, b: 0.06 },
  { w: 'have', a: 0.88, b: 0.97 },
  { w: 'half', a: 0.71, b: 0.03 },
  { w: 'hare', a: 0.64, b: 0.02 },
];
const T = { wave: 500, list: 1000, read: 2300, rank: 3600, fix: 4900, end: 8200 };

export default function ContextDemo() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(T.end, vis, T.fix + 600);
  const step = at(t, [T.wave, T.list, T.read, T.rank, T.fix]);
  const ranked = step >= 3;
  const order = [...CANDS].sort((x, y) => (ranked ? y.b - x.b : y.a - x.a));
  const fade = t > T.end - 450;

  return (
    <div className="dm dm-white" ref={box} aria-hidden="true">
      <Stage nw={360}>
        {() => (
          <motion.div animate={{ opacity: fade ? 0 : 1 }} transition={{ duration: 0.4 }} style={{ position: 'absolute', inset: 0 }}>
            <p className="dm-sent">
              <motion.span className="dm-read" animate={{ opacity: step === 2 ? 1 : 0 }} transition={{ duration: 0.3 }} />
              <span className={step === 2 ? 'scan' : ''}>I</span>{' '}
              <Word text={step >= 4 ? 'have' : 'hafe'} v={step >= 4 ? 1 : 0} mode={step >= 4 ? 'fixed' : step >= 0 ? 'typo' : 'plain'} hot={step >= 1 && step < 4} />{' '}
              <span className={step === 2 ? 'scan d1' : ''}>a meeting</span>{' '}
              <span className={step === 2 ? 'scan d2' : ''}>at noon.</span>
            </p>

            <motion.div className="dm-ai" animate={{ opacity: step >= 2 ? 1 : 0, y: step >= 2 ? 0 : 6 }} transition={{ duration: 0.35 }}>
              <Sparkles /> {step >= 3 ? 'Ranked by the sentence' : 'Reading the sentence…'}
            </motion.div>

            <motion.div className="dm-cands" animate={{ opacity: step >= 1 ? 1 : 0, y: step >= 1 ? 0 : 14 }} transition={{ type: 'spring', stiffness: 300, damping: 30 }}>
              {order.map((c, i) => {
                const v = ranked ? c.b : c.a;
                const top = i === 0;
                return (
                  <motion.div key={c.w} layout transition={{ type: 'spring', stiffness: 380, damping: 32 }} className={`row ${top && ranked ? 'win' : ''}`}>
                    <span className="w">{c.w}</span>
                    <span className="bar"><motion.i initial={false} animate={{ scaleX: v }} transition={{ type: 'spring', stiffness: 120, damping: 22 }} /></span>
                  </motion.div>
                );
              })}
            </motion.div>
          </motion.div>
        )}
      </Stage>
    </div>
  );
}
