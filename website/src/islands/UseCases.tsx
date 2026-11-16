import { useEffect, useRef, useState } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { Mail, MessageCircle, Sparkles, FileText, Languages, ArrowUp, Send, Bold, Italic, Underline, AlignLeft } from 'lucide-react';
import { Stage, Typed, plan, planEnd, useInView, useReducedMotion, useSize, view, type Planned, type Tok } from './kit';
import './kit.css';
import './usecases.css';

type Case = { key: string; icon: typeof Mail; title: string; body: string; toks: Tok[] };

const CASES: Case[] = [
  {
    key: 'email',
    icon: Mail,
    title: 'Emails you don’t reread',
    body: 'Send it on the first try. Typefix catches “recieved” and “tommorow” before the person reading it does.',
    toks: [
      { w: 'Hi' }, { w: 'Jonas,' }, { w: 'I' }, { w: 'just' }, { w: 'recieved', fix: 'received', kind: 'auto' }, { w: 'the' }, { w: 'contract.' },
      { w: 'Everything' }, { w: 'looks' }, { w: 'good,' }, { w: 'I’ll' }, { w: 'sign' }, { w: 'it' }, { w: 'tommorow', fix: 'tomorrow', kind: 'auto' }, { w: 'and' }, { w: 'send' }, { w: 'it' }, { w: 'back.', tail: '' },
    ],
  },
  {
    key: 'chat',
    icon: MessageCircle,
    title: 'Quick replies stay quick',
    body: 'Fast messages, no follow-up that starts with an asterisk. In Messages, Slack, WhatsApp and the rest.',
    toks: [{ w: 'Yes!' }, { w: 'Runing', fix: 'Running', kind: 'auto' }, { w: '10' }, { w: 'min' }, { w: 'late,' }, { w: 'save' }, { w: 'me' }, { w: 'a' }, { w: 'seat', tail: '' }],
  },
  {
    key: 'ai',
    icon: Sparkles,
    title: 'Prompts that say what you mean',
    body: 'Claude, ChatGPT and Codex read every word. Type your prompt fast and it still says exactly what you meant.',
    toks: [
      { w: 'Refactor' }, { w: 'the' }, { w: 'checkout' }, { w: 'flow' }, { w: 'so' }, { w: 'it' }, { w: 'handels', fix: 'handles', kind: 'auto' }, { w: 'expired' }, { w: 'cards' },
      { w: 'and' }, { w: 'retrys', fix: 'retries', kind: 'auto' }, { w: 'once' }, { w: 'before' }, { w: 'showing' }, { w: 'an' }, { w: 'eror.', fix: 'error.', kind: 'auto', tail: '' },
    ],
  },
  {
    key: 'docs',
    icon: FileText,
    title: 'Drafts that look final',
    body: 'In Word, Pages and Google Docs, typos are gone before anyone reviews the draft.',
    toks: [
      { w: 'Revenue' }, { w: 'grew' }, { w: '18%' }, { w: 'this' }, { w: 'quater,', fix: 'quarter,', kind: 'auto' }, { w: 'mostly' }, { w: 'from' }, { w: 'new' }, { w: 'customers' }, { w: 'in' }, { w: 'Germany' },
      { w: 'adn', fix: 'and', kind: 'auto' }, { w: 'the' }, { w: 'Nordics.' }, { w: 'We' }, { w: 'expect' }, { w: 'simillar', fix: 'similar', kind: 'auto' }, { w: 'growth' }, { w: 'next' }, { w: 'year.', tail: '' },
    ],
  },
  {
    key: 'lang',
    icon: Languages,
    title: 'English, with confidence',
    body: 'Writing in a language that isn’t your first? Typefix reads the words around a typo, so the fix fits the sentence.',
    toks: [
      { w: 'I' }, { w: 'hafe', fix: 'have', kind: 'auto' }, { w: 'been' }, { w: 'working' }, { w: 'hear', fix: 'here', kind: 'auto' }, { w: 'for' }, { w: 'two' }, { w: 'years' },
      { w: 'and' }, { w: 'I' }, { w: 'am' }, { w: 'realy', fix: 'really', kind: 'auto' }, { w: 'happy' }, { w: 'with' }, { w: 'the', tail: '' }, { w: ' the', fix: '', kind: 'auto' }, { w: 'team.', tail: '' },
    ],
  },
];
// In "with the the team" the second "the" melts away.

const START = 700;
const PLANS: Planned[][] = CASES.map((c) => plan(c.toks, START, 52));
const AFTER = [2300, 3400, 3000, 2200, 2200];
const DURS = PLANS.map((p, i) => planEnd(p) + AFTER[i]);

/* ---------- The five scenes ---------- */

function EmailScene({ t, i }: { t: number; i: number }) {
  const e = planEnd(PLANS[i]);
  const sent = t > e + 1100;
  return (
    <>
    <AnimatePresence>
      {sent && (
        <motion.div key="sent" className="uc-sent" initial={{ opacity: 0, scale: 0.8, y: 10 }} animate={{ opacity: 1, scale: 1, y: 0 }} transition={{ type: 'spring', stiffness: 420, damping: 26, delay: 0.25 }}>
          <Send /> Sent, no typos
        </motion.div>
      )}
    </AnimatePresence>
    <motion.div className="uc-win uc-mail" animate={sent ? { y: -40, scale: 0.9, opacity: 0 } : { y: 0, scale: 1, opacity: 1 }} transition={sent ? { duration: 0.6, ease: [0.5, 0, 0.75, 0] } : { duration: 0.01 }}>
      <div className="uc-bar">
        <i /><i /><i /><span className="ttl">Re: Contract</span>
        <motion.span className="send" animate={{ scale: t > e + 700 && t < e + 1000 ? 0.86 : 1 }}><Send /></motion.span>
      </div>
      <div className="uc-field"><span>To:</span><b>Jonas Berg</b></div>
      <div className="uc-field"><span>Subject:</span>Re: Contract</div>
      <p className="uc-text"><Typed words={view(PLANS[i], t)} /></p>
      <div className="uc-quote">
        <b>On Monday, Jonas Berg wrote:</b>
        Here is the contract we talked about. Let me know if anything needs changing.
      </div>
    </motion.div>
    </>
  );
}

function ChatScene({ t, i }: { t: number; i: number }) {
  const e = planEnd(PLANS[i]);
  const sent = t > e + 900;
  const reply = t > e + 2000;
  const words = view(PLANS[i], sent ? 0 : t);
  const final = view(PLANS[i], 1e9);
  return (
    <div className="uc-win uc-chat">
      <div className="uc-bar"><i /><i /><i /><span className="ttl">Emma</span></div>
      <div className="uc-thread">
        <div className="b in">Are you still coming tonight?</div>
        <AnimatePresence>
          {sent && (
            <motion.div key="out" className="b out" initial={{ opacity: 0, y: 40, scale: 0.85 }} animate={{ opacity: 1, y: 0, scale: 1 }} transition={{ type: 'spring', stiffness: 380, damping: 28 }} style={{ transformOrigin: 'bottom right' }}>
              <Typed words={final} caret={false} />
            </motion.div>
          )}
          {reply && (
            <motion.div key="re" className="b in" initial={{ opacity: 0, y: 20, scale: 0.9 }} animate={{ opacity: 1, y: 0, scale: 1 }} transition={{ type: 'spring', stiffness: 380, damping: 28 }} style={{ transformOrigin: 'bottom left' }}>
              Perfect, see you soon
            </motion.div>
          )}
        </AnimatePresence>
      </div>
      <div className="uc-input">
        <span className="txt">{sent ? <span className="ph">iMessage</span> : <Typed words={words} />}</span>
        <motion.span className="go" animate={{ scale: t > e + 600 && t < e + 900 ? 0.85 : 1, opacity: sent ? 0.3 : 1 }}><ArrowUp /></motion.span>
      </div>
    </div>
  );
}

function AiScene({ t, i }: { t: number; i: number }) {
  const e = planEnd(PLANS[i]);
  const sent = t > e + 900;
  return (
    <div className="uc-win uc-ai">
      <div className="uc-bar"><i /><i /><i /><span className="ttl">New chat</span></div>
      <div className="uc-ai-body">
        <AnimatePresence mode="wait">
          {!sent ? (
            <motion.div key="ask" className="uc-ai-hello" exit={{ opacity: 0, y: -10 }}>
              <span className="spark"><Sparkles /></span>
              What should we work on?
            </motion.div>
          ) : (
            <motion.div key="ans" className="uc-ai-ans" initial={{ opacity: 0, y: 10 }} animate={{ opacity: 1, y: 0 }}>
              <div className="me"><Typed words={view(PLANS[i], 1e9)} caret={false} /></div>
              <div className="lines">{[0.92, 0.78, 0.86, 0.5].map((w, k) => <motion.i key={k} initial={{ scaleX: 0 }} animate={{ scaleX: w }} transition={{ delay: 0.3 + k * 0.18, duration: 0.6, ease: [0.22, 1, 0.36, 1] }} />)}</div>
            </motion.div>
          )}
        </AnimatePresence>
      </div>
      <div className="uc-prompt">
        <p className="txt">{sent ? <span className="ph">Reply…</span> : <Typed words={view(PLANS[i], t)} />}</p>
        <motion.span className="go" animate={{ scale: t > e + 600 && t < e + 900 ? 0.85 : 1 }}><ArrowUp /></motion.span>
      </div>
    </div>
  );
}

function DocScene({ t, i }: { t: number; i: number }) {
  return (
    <div className="uc-win uc-doc">
      <div className="uc-bar">
        <i /><i /><i /><span className="ttl">Q4 Report.docx</span>
      </div>
      <div className="uc-tools"><Bold /><Italic /><Underline /><span className="sep" /><AlignLeft /><span className="sep" /><span className="sz">Body · 12</span></div>
      <div className="uc-page">
        <h4>Q4 Report</h4>
        <small>Finance · Draft</small>
        <p className="uc-text"><Typed words={view(PLANS[i], t)} /></p>
        <div className="ghost"><i /><i /><i style={{ width: '62%' }} /></div>
      </div>
    </div>
  );
}

function LangScene({ t, i }: { t: number; i: number }) {
  const words = view(PLANS[i], t);
  return (
    <div className="uc-win uc-notes">
      <div className="uc-bar"><i /><i /><i /><span className="ttl">Notes</span></div>
      <div className="uc-notes-body">
        <h4>Cover letter</h4>
        <p className="uc-text"><Typed words={words} /></p>
        <motion.div className="uc-ctx" animate={{ opacity: words.some((w) => w.id === '4' && w.mode === 'fixed') ? 1 : 0, y: words.some((w) => w.id === '4' && w.mode === 'fixed') ? 0 : 8 }}>
          <Sparkles /> “hear” or “here”? The sentence decides.
        </motion.div>
      </div>
    </div>
  );
}

const SCENES = [EmailScene, ChatScene, AiScene, DocScene, LangScene];

export default function UseCases() {
  const box = useRef<HTMLDivElement>(null);
  const vis = useInView(box, 0.3);
  const reduce = useReducedMotion();
  const [i, setI] = useState(0);
  const [t, setT] = useState(0);
  const acc = useRef(0);
  const { w } = useSize(box, 1000, 600);
  const narrow = w < 820;

  useEffect(() => {
    if (reduce) { setT(DURS[i] - 600); return; }
    if (!vis) return;
    let raf = 0;
    let last = performance.now();
    let shown = -1;
    const tick = (now: number) => {
      acc.current += Math.min(now - last, 64);
      last = now;
      if (acc.current >= DURS[i]) {
        acc.current = 0;
        setI((x) => (x + 1) % CASES.length);
        setT(0);
        return;
      }
      const q = Math.floor(acc.current / 25);
      if (q !== shown) { shown = q; setT(acc.current); }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [i, vis, reduce]);

  const pick = (k: number) => {
    acc.current = 0;
    setT(0);
    setI(k);
  };

  const Scene = SCENES[i];
  const c = CASES[i];

  return (
    <div className={`uc ${narrow ? 'narrow' : ''}`} ref={box}>
      <div className="uc-list" role="tablist" aria-label="Use cases">
        {CASES.map((x, k) => {
          const on = k === i;
          const I = x.icon;
          return (
            <button key={x.key} role="tab" aria-selected={on} className={`uc-tab ${on ? 'on' : ''}`} onClick={() => pick(k)}>
              <span className="ic"><I /></span>
              <span className="tx">
                <b>{x.title}</b>
                {!narrow && (
                  <motion.span className="body" initial={false} animate={{ height: on ? 'auto' : 0, opacity: on ? 1 : 0 }} transition={{ type: 'spring', stiffness: 300, damping: 34 }}>
                    <span className="in">{x.body}</span>
                  </motion.span>
                )}
              </span>
              {on && <span className="prog"><i style={{ transform: `scaleX(${Math.min(1, t / DURS[i])})` }} /></span>}
            </button>
          );
        })}
      </div>
      <div className="uc-stage" aria-hidden="true">
        <div className={`aurora uc-au-${c.key}`}><i /><i /><i /><i /><i /></div>
        <Stage nw={narrow ? 420 : 560}>
          {(_, nh) => (
            <AnimatePresence mode="popLayout" initial={false}>
              <motion.div key={c.key} className="uc-scene" style={{ height: nh }} initial={{ opacity: 0, y: 30, scale: 0.97 }} animate={{ opacity: 1, y: 0, scale: 1 }} exit={{ opacity: 0, y: -20, scale: 0.98 }} transition={{ type: 'spring', stiffness: 260, damping: 30 }}>
                <Scene t={t} i={i} />
              </motion.div>
            </AnimatePresence>
          )}
        </Stage>
      </div>
      {narrow && (
        <AnimatePresence mode="wait" initial={false}>
          <motion.p key={c.key} className="uc-mbody" initial={{ opacity: 0, y: 6 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0, y: -6 }} transition={{ duration: 0.25 }}>
            {c.body}
          </motion.p>
        </AnimatePresence>
      )}
    </div>
  );
}
