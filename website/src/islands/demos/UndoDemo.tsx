import { useRef, type RefObject } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { BookText } from 'lucide-react';
import { Cursor, FixedCard, Stage, Typed, at, plan, planEnd, useAnchors, useClock, useInView, view, type Tok } from '../kit';

const TOKS: Tok[] = [
  { w: 'Lunch' },
  { w: 'with' },
  { w: 'Kasia', fix: 'Kasha', kind: 'auto', id: 'k' },
  { w: 'on' },
  { w: 'Friday?', tail: '' },
];
const P = plan(TOKS, 600, 72);
const E = planEnd(P);
const T = { go: E + 500, card: E + 1300, toKeep: E + 2000, press: E + 2600, keep: E + 2750, toast: E + 2900, away: E + 4600, end: E + 6200 };

function Inner({ s, t, root }: { s: number; t: number; root: RefObject<HTMLDivElement | null> }) {
  const step = at(t, [T.go, T.card, T.toKeep, T.press, T.keep, T.toast, T.away]);
  const kept = step >= 4;
  const words = view(P, t);
  const a = useAnchors(root, s, `${step}-${words.filter((w) => w.visible).length}`);
  const k = a.k;
  const keep = a.keep;
  let cx = 300, cy = 300, hidden = true;
  if (step >= 0 && k) { hidden = false; cx = k.x + k.w * 0.5; cy = k.y + k.h * 0.6; }
  if (step >= 2 && keep) { cx = keep.x + keep.w * 0.5; cy = keep.y + keep.h * 0.6; }
  if (step >= 6) { cx += 60; cy += 90; hidden = true; }
  const card = step >= 1 && step < 4 && k;

  return (
    <>
      <div className="dm-note glass">
        <div className="dm-note-h">
          <span className="av blue">K</span>
          <span><b>Kasia</b><small>Slack · Direct message</small></span>
        </div>
        <motion.p className="dm-big" animate={{ opacity: t > T.end - 450 ? 0 : 1 }}>
          <Typed
            words={words}
            over={(w) => (w.id === 'k' && kept ? { text: 'Kasia', mode: 'plain', v: 2 } : w.id === 'k' && card ? { hot: true } : {})}
          />
        </motion.p>
      </div>
      <AnimatePresence>
        {card && <FixedCard key="c" from="Kasia" to="Kasha" press={step === 3 ? 'keep' : undefined} style={{ left: Math.max(8, k.x - 70), top: k.y + k.h + 10 }} />}
      </AnimatePresence>
      <AnimatePresence>
        {step >= 5 && t < T.end - 450 && (
          <motion.div className="dm-toast glass" initial={{ opacity: 0, y: 16, scale: 0.96 }} animate={{ opacity: 1, y: 0, scale: 1 }} exit={{ opacity: 0, y: 8 }} transition={{ type: 'spring', stiffness: 420, damping: 30 }}>
            <span className="ic"><BookText /></span>
            <span><b>“Kasia” added</b><small>Personal Dictionary</small></span>
          </motion.div>
        )}
      </AnimatePresence>
      <Cursor x={cx} y={cy} hidden={hidden} down={step === 3} dur={0.7} />
    </>
  );
}

export default function UndoDemo() {
  const box = useRef<HTMLDivElement>(null);
  const root = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(T.end, vis, T.card + 200);
  return (
    <div className="dm" ref={box} aria-hidden="true">
      <div className="aurora soft b"><i /><i /><i /><i /><i /></div>
      <Stage nw={360} innerRef={root}>{(s) => <Inner s={s} t={t} root={root} />}</Stage>
    </div>
  );
}
