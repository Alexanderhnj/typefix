import { useRef } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { Paperclip, Send, Type } from 'lucide-react';
import { Cursor, FixedCard, Stage, SuggestCard, Typed, at, plan, planEnd, useAnchors, useClock, useInView, useSize, view, type Tok } from './kit';
import './kit.css';
import './hero.css';

const START = 1100;
const BASE: Tok[] = [
  { w: 'I' },
  { w: 'hafe', fix: 'have', kind: 'auto', id: 'hafe' },
  { w: 'a' },
  { w: 'meeting' },
  { w: 'tomorow', fix: 'tomorrow', kind: 'auto', tail: ' ' },
  { w: 'morning,' },
  { w: 'so' },
  { w: 'lets', fix: 'let’s', kind: 'auto' },
  { w: 'move' },
  { w: 'our' },
  { w: 'call' },
  { w: 'to' },
  { w: '2pm.' },
  { w: 'It' },
  { w: 'will' },
  { w: 'eb', fix: 'be', kind: 'suspect', id: 'eb' },
  { w: 'fine,' },
  { w: 'thanks' },
  { w: 'forthe', fix: 'for the', kind: 'auto' },
  { w: 'patience!', tail: '' },
];
const P0 = plan(BASE, START, 54);
const E = planEnd(P0);
// After typing: point at "eb", pick "be", then rest on "have" to show what was fixed.
const T = {
  go: E + 500,
  card: E + 1350,
  toChip: E + 2050,
  press: E + 2550,
  pick: E + 2700,
  toHave: E + 3250,
  fixedCard: E + 4050,
  away: E + 6400,
  fade: E + 7300,
  end: E + 7900,
};
const P = P0.map((p) => (p.id === 'eb' ? { ...p, fixAt: T.pick } : p));

export default function HeroDemo() {
  const box = useRef<HTMLDivElement>(null);
  const root = useRef<HTMLDivElement>(null);
  const vis = useInView(box, 0.2);
  const { w } = useSize(box, 1000, 600);
  const t = useClock(T.end, vis, T.fixedCard + 300);
  const words = view(P, t);
  const fixes = words.filter((x) => x.mode === 'fixed').length;
  const narrow = w < 640;
  const nw = narrow ? 470 : 1000;

  const step = at(t, [T.go, T.card, T.toChip, T.press, T.pick, T.toHave, T.fixedCard, T.away]);
  const a = useAnchors(root, w / nw, `${step}-${fixes}-${narrow}`);
  const eb = a.eb;
  const have = a.hafe;
  const chip = a['chip-0'];

  // Where the pointer is.
  let cx = nw * 0.82, cy = 420, hidden = true, down = false;
  if (step >= 0 && eb) {
    hidden = false;
    cx = eb.x + eb.w * 0.55;
    cy = eb.y + eb.h * 0.55;
  }
  if (step >= 2 && chip) {
    cx = chip.x + chip.w * 0.5;
    cy = chip.y + chip.h * 0.55;
  }
  if (step === 3) down = true;
  if (step >= 5 && have) {
    cx = have.x + have.w * 0.5;
    cy = have.y + have.h * 0.6;
  }
  if (step >= 7) {
    cx += 160;
    cy += 120;
    hidden = true;
  }

  const ebCard = step >= 1 && step < 4 && eb;
  const haveCard = step >= 6 && step < 7 && have;
  const fade = t >= T.fade;

  return (
    <div className="hd" ref={box} aria-hidden="true">
      <div className="aurora"><i /><i /><i /><i /><i /></div>
      <Stage nw={nw} innerRef={root}>
        {(_, nh) => (
          <>
            <div className="hd-menubar">
              <b>Mail</b><span>File</span><span>Edit</span><span>View</span><span>Message</span>
              <span className="grow" />
              <span className="hd-tf">
                <span className="glyph">Aa</span>
                <AnimatePresence>
                  {fixes > 0 && (
                    <motion.span className="count" initial={{ opacity: 0, width: 0 }} animate={{ opacity: 1, width: 'auto' }} exit={{ opacity: 0, width: 0 }}>
                      <AnimatePresence mode="popLayout" initial={false}>
                        <motion.b key={fixes} initial={{ y: 8, opacity: 0 }} animate={{ y: 0, opacity: 1 }} exit={{ y: -8, opacity: 0 }} transition={{ type: 'spring', stiffness: 500, damping: 30 }}>
                          {fixes}
                        </motion.b>
                      </AnimatePresence>
                      &nbsp;fixed
                    </motion.span>
                  )}
                </AnimatePresence>
              </span>
              <span>Tue 9:41</span>
            </div>

            <div className="hd-mail" style={{ width: narrow ? nw - 28 : 760, left: narrow ? 14 : (nw - 760) / 2, top: narrow ? 48 : 66, height: nh }}>
              <div className="hd-tb">
                <i /><i /><i />
                <span className="ttl">Tomorrow</span>
                <span className="tools">
                  <Type />
                  <Paperclip />
                  <span className="send"><Send /></span>
                </span>
              </div>
              <div className="hd-field"><span>To:</span><b className="tok">Sam Lee</b></div>
              <div className="hd-field"><span>Subject:</span>Tomorrow</div>
              <motion.div className="hd-body" animate={{ opacity: fade ? 0 : 1 }} transition={{ duration: 0.5 }}>
                <p>Hi Sam,</p>
                <p className="typed">
                  <Typed words={words} over={(x) => (x.id === 'eb' && ebCard ? { hot: true } : x.id === 'hafe' && haveCard ? { hot: true } : {})} />
                </p>
              </motion.div>
              <div className="hd-quote">
                <b>On Monday, Sam Lee wrote:</b>
                Can we do our call at 10 tomorrow? Happy to move it if that’s tricky.
              </div>
            </div>

            <AnimatePresence>
              {ebCard && (
                <SuggestCard key="eb" kind="suspect" word="eb" options={['be', 'ebb', 'web']} press={step === 3 ? 0 : -1} style={{ left: eb.x - 16, top: eb.y + eb.h + 10 }} />
              )}
              {haveCard && <FixedCard key="have" from="hafe" to="have" style={{ left: have.x - 16, top: have.y + have.h + 10 }} />}
            </AnimatePresence>
            <Cursor x={cx} y={cy} hidden={hidden} down={down} dur={step >= 5 ? 0.9 : 0.75} />
          </>
        )}
      </Stage>
    </div>
  );
}
