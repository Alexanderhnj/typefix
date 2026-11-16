import { useRef, type RefObject } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { Cursor, Stage, SuggestCard, Typed, at, plan, planEnd, useAnchors, useClock, useInView, view, type Tok } from '../kit';

const TOKS: Tok[] = [
  { w: 'It' },
  { w: 'will' },
  { w: 'eb', fix: 'be', kind: 'suspect', id: 'eb' },
  { w: 'fine.', tail: ' ' },
  { w: 'They' },
  { w: 'left' },
  { w: 'there', fix: 'their', kind: 'suspect', id: 'there' },
  { w: 'keys' },
  { w: 'at' },
  { w: 'home.', tail: '' },
];
const P0 = plan(TOKS, 600, 66);
const E = planEnd(P0);
const T = { ebFix: E + 700, go: E + 1500, card: E + 2300, toChip: E + 3000, press: E + 3500, pick: E + 3650, away: E + 4300, end: E + 6600 };
const P = P0.map((p) => (p.id === 'eb' ? { ...p, fixAt: T.ebFix } : p.id === 'there' ? { ...p, fixAt: T.pick } : p));

function Inner({ s, t, root }: { s: number; t: number; root: RefObject<HTMLDivElement | null> }) {
  const step = at(t, [T.go, T.card, T.toChip, T.press, T.pick, T.away]);
  const words = view(P, t);
  const a = useAnchors(root, s, `${step}-${words.filter((w) => w.mode === 'fixed').length}-${words.filter((w) => w.visible).length > 5}`);
  const w = a.there;
  const chip = a['chip-0'];
  let cx = 320, cy = 330, hidden = true;
  if (step >= 0 && w) { hidden = false; cx = w.x + w.w * 0.5; cy = w.y + w.h * 0.6; }
  if (step >= 2 && chip) { cx = chip.x + chip.w * 0.5; cy = chip.y + chip.h * 0.55; }
  if (step >= 5) { cx += 70; cy += 70; hidden = true; }
  const card = step >= 1 && step < 4 && w;

  return (
    <>
      <div className="dm-doc">
        <p className="dm-big">
          <Typed words={words} over={(x) => (x.id === 'there' && card ? { hot: true } : {})} />
        </p>
      </div>
      <div className="dm-legend">
        <span><i className="lg wave" />Spelling</span>
        <span><i className="lg dots" />Did you mean</span>
        <span><i className="lg wave y" />Grammar</span>
        <span><i className="lg line" />Fixed</span>
      </div>
      <AnimatePresence>
        {card && <SuggestCard key="c" kind="suspect" word="there" options={['their', 'they’re']} press={step === 3 ? 0 : -1} style={{ left: Math.max(8, Math.min(w.x - 16, 360 - 236)), top: w.y + w.h + 10 }} />}
      </AnimatePresence>
      <Cursor x={cx} y={cy} hidden={hidden} down={step === 3} dur={0.7} />
    </>
  );
}

export default function SuspectDemo() {
  const box = useRef<HTMLDivElement>(null);
  const root = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(T.end, vis, T.card + 300);
  const fade = t > T.end - 450;
  return (
    <div className="dm dm-paper" ref={box} aria-hidden="true">
      <motion.div style={{ position: 'absolute', inset: 0 }} animate={{ opacity: fade ? 0 : 1 }}>
        <Stage nw={360} innerRef={root}>{(s) => <Inner s={s} t={t} root={root} />}</Stage>
      </motion.div>
    </div>
  );
}
