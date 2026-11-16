import { useRef } from 'react';
import { motion } from 'motion/react';
import { Stage, Typed, plan, view, useClock, useInView, type Tok } from '../kit';

// One line typed in each app. Icons are plain colour tiles, not the apps' own.
const APPS: { name: string; c: string; l: string; toks: Tok[] }[] = [
  { name: 'Mail', c: 'linear-gradient(180deg,#5ab8ff,#1a7cf5)', l: 'M', toks: [{ w: 'Thanks' }, { w: 'agian', fix: 'again', kind: 'auto' }, { w: 'for' }, { w: 'today!', tail: '' }] },
  { name: 'Notes', c: 'linear-gradient(180deg,#ffd95a,#f5b400)', l: 'N', toks: [{ w: 'Buy' }, { w: 'tomatos', fix: 'tomatoes', kind: 'auto' }, { w: 'and' }, { w: 'basil', tail: '' }] },
  { name: 'Safari', c: 'linear-gradient(180deg,#6ad1ff,#2f8bff)', l: 'S', toks: [{ w: 'cheap' }, { w: 'fligths', fix: 'flights', kind: 'auto' }, { w: 'to' }, { w: 'Rome', tail: '' }] },
  { name: 'Word', c: 'linear-gradient(180deg,#4d8cff,#1f5fd6)', l: 'W', toks: [{ w: 'The' }, { w: 'goverment', fix: 'government', kind: 'auto' }, { w: 'said', tail: '' }] },
  { name: 'Slack', c: 'linear-gradient(180deg,#c56be8,#7b3fd1)', l: '#', toks: [{ w: 'Shipping' }, { w: 'it' }, { w: 'tonigth', fix: 'tonight', kind: 'auto', tail: '' }] },
  { name: 'Claude', c: 'linear-gradient(180deg,#f0a07a,#d9744e)', l: 'C', toks: [{ w: 'Summarize' }, { w: 'this' }, { w: 'artcile', fix: 'article', kind: 'auto', tail: '' }] },
  { name: 'Codex', c: 'linear-gradient(180deg,#3a3a40,#111114)', l: '›_', toks: [{ w: 'Fix' }, { w: 'the' }, { w: 'flaky' }, { w: 'tset', fix: 'test', kind: 'auto', tail: '' }] },
];
const PLANS = APPS.map((a) => plan(a.toks, 350, 62));
const STEP = 2300;
const END = APPS.length * STEP;

export default function AppsDemo() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(END, vis, 1800);
  const k = Math.floor(t / STEP);
  const local = t - k * STEP;

  return (
    <div className="dm" ref={box} aria-hidden="true">
      <div className="aurora soft d"><i /><i /><i /><i /><i /></div>
      <Stage nw={360}>
        {(_, nh) => (
          <div className="ap-deck" style={{ height: nh }}>
            {APPS.map((a, i) => {
              // Position in the deck: 0 is the front card, then 1, 2 behind it; the one before leaves upward.
              const d = (i - k + APPS.length) % APPS.length;
              const leaving = d === APPS.length - 1;
              const y = leaving ? -60 : d * -18;
              const scale = leaving ? 1.04 : 1 - d * 0.06;
              const opacity = leaving ? 0 : d > 2 ? 0 : 1 - d * 0.18;
              const words = d === 0 ? view(PLANS[i], local) : view(PLANS[i], 99999);
              return (
                <motion.div
                  key={a.name}
                  className="ap-card"
                  initial={false}
                  animate={{ y, scale, opacity, filter: d === 0 || leaving ? 'blur(0px)' : `blur(${d * 0.6}px)` }}
                  transition={{ type: 'spring', stiffness: 260, damping: 30 }}
                  style={{ zIndex: 10 - d }}
                >
                  <div className="ap-top">
                    <span className="ap-ic" style={{ background: a.c }}>{a.l}</span>
                    <b>{a.name}</b>
                    <span className="ap-on">Typefix on</span>
                  </div>
                  <p className="ap-line">
                    <Typed words={words} caret={d === 0} />
                  </p>
                </motion.div>
              );
            })}
            <div className="ap-names">
              {APPS.map((a, i) => (
                <motion.span key={a.name} animate={{ opacity: i === k ? 1 : 0.38, scale: i === k ? 1.06 : 1 }} transition={{ duration: 0.3 }}>
                  {a.name}
                </motion.span>
              ))}
            </div>
          </div>
        )}
      </Stage>
    </div>
  );
}
