import { useRef, type RefObject } from 'react';
import { motion } from 'motion/react';
import { Wifi, WifiOff, Laptop, Lock } from 'lucide-react';
import { Cursor, Stage, Typed, at, plan, planEnd, useAnchors, useClock, useInView, view, type Tok } from '../kit';

const TOKS: Tok[] = [
  { w: 'Writing' },
  { w: 'on' },
  { w: 'the' },
  { w: 'plane,' },
  { w: 'no' },
  { w: 'wifi,' },
  { w: 'stil', fix: 'still', kind: 'auto' },
  { w: 'checked.', tail: '' },
];
const T0 = { go: 400, press: 1300, off: 1450, away: 1900 };
const P = plan(TOKS, 2300, 66);
const END = planEnd(P) + 2600;

function Inner({ s, t, root }: { s: number; t: number; root: RefObject<HTMLDivElement | null> }) {
  const step = at(t, [T0.go, T0.press, T0.off, T0.away]);
  const off = step >= 2 && t < END - 300;
  const a = useAnchors(root, s, step);
  const sw = a.sw;
  let cx = 300, cy = 220, hidden = true;
  if (step >= 0 && sw) { hidden = false; cx = sw.x + sw.w * 0.5; cy = sw.y + sw.h * 0.6; }
  if (step >= 3) { cx += 60; cy += 80; hidden = true; }
  const words = view(P, t);

  return (
    <>
      <div className="pv-cc glass">
        <motion.span className="pv-ic" animate={{ backgroundColor: off ? 'rgba(0,0,0,0.08)' : '#6661ff', color: off ? '#6e6e73' : '#fff' }} transition={{ duration: 0.25 }}>
          {off ? <WifiOff /> : <Wifi />}
        </motion.span>
        <span className="pv-l"><b>Wi-Fi</b><small>{off ? 'Off' : 'Home'}</small></span>
        <span className={`pv-sw ${off ? '' : 'on'}`} data-a="sw"><motion.i layout transition={{ type: 'spring', stiffness: 600, damping: 32 }} /></span>
      </div>
      <div className="pv-field glass">
        <p className="dm-big"><Typed words={words} /></p>
      </div>
      <motion.div className="pv-badge" animate={{ opacity: words.some((w) => w.mode === 'fixed') ? 1 : 0.0, y: words.some((w) => w.mode === 'fixed') ? 0 : 8 }} transition={{ type: 'spring', stiffness: 380, damping: 28 }}>
        <Laptop /> Checked on this Mac <Lock className="lk" />
      </motion.div>
      <Cursor x={cx} y={cy} hidden={hidden} down={step === 1} dur={0.7} />
    </>
  );
}

export default function PrivateDemo() {
  const box = useRef<HTMLDivElement>(null);
  const root = useRef<HTMLDivElement>(null);
  const vis = useInView(box);
  const t = useClock(END, vis, END - 900);
  return (
    <div className="dm" ref={box} aria-hidden="true">
      <div className="aurora soft e"><i /><i /><i /><i /><i /></div>
      <Stage nw={360} innerRef={root}>{(s) => <Inner s={s} t={t} root={root} />}</Stage>
    </div>
  );
}
