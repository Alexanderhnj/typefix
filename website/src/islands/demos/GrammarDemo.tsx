import { useRef } from 'react';
import { motion } from 'motion/react';
import { Stage, Word, at, useClock, useInView } from '../kit';

const ROWS = [
  { pre: '', w: 'i', fix: 'I', post: ' think so', tag: 'Capital' },
  { pre: 'See you on ', w: 'monday', fix: 'Monday', post: '', tag: 'Weekday' },
  { pre: 'It was ', w: 'the the', fix: 'the', post: ' best', tag: 'Twice' },
  { pre: '', w: 'a', fix: 'an', post: ' apple a day', tag: 'a or an' },
  { pre: 'I ', w: 'dont', fix: 'don’t', post: ' know', tag: 'Apostrophe' },
];
const STEP = 1050;
const END = ROWS.length * STEP + 2600;

export default function GrammarDemo() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(END, vis, END - 700);
  const fade = t > END - 450;
  return (
    <div className="dm" ref={box} aria-hidden="true">
      <div className="aurora soft c"><i /><i /><i /><i /><i /></div>
      <Stage nw={360}>
        {() => (
          <motion.div className="gr-list glass" animate={{ opacity: fade ? 0 : 1 }} transition={{ duration: 0.4 }}>
            {ROWS.map((r, i) => {
              const local = t - i * STEP - 300;
              const s = at(local, [0, 650]);
              return (
                <motion.div key={i} className="gr-row" initial={false} animate={{ opacity: s >= 0 ? 1 : 0.28 }} transition={{ duration: 0.3 }}>
                  <span className="txt">
                    {r.pre}
                    <Word text={s >= 1 ? r.fix : r.w} v={s >= 1 ? 1 : 0} mode={s >= 1 ? 'fixed' : s >= 0 ? 'grammar' : 'plain'} />
                    {r.post}
                  </span>
                  <motion.span className="tag" initial={false} animate={{ opacity: s >= 1 ? 1 : 0, scale: s >= 1 ? 1 : 0.8 }} transition={{ type: 'spring', stiffness: 500, damping: 28 }}>
                    {r.tag}
                  </motion.span>
                </motion.div>
              );
            })}
          </motion.div>
        )}
      </Stage>
    </div>
  );
}
