import { useEffect, useRef, useState } from 'react';
import { ChevronLeft, ChevronRight } from 'lucide-react';
import AutoFixDemo from './demos/AutoFixDemo';
import UndoDemo from './demos/UndoDemo';
import ContextDemo from './demos/ContextDemo';
import SuspectDemo from './demos/SuspectDemo';
import SpacesDemo from './demos/SpacesDemo';
import GrammarDemo from './demos/GrammarDemo';
import LearnDemo from './demos/LearnDemo';
import AppsDemo from './demos/AppsDemo';
import PrivateDemo from './demos/PrivateDemo';
import './kit.css';
import './demos/demos.css';
import './carousel.css';

const CARDS = [
  {
    k: 'Auto-fix',
    h: 'Fixed before you notice.',
    p: 'Finish a word and a clear typo is corrected on the spot, right where you typed it. No popups, and no autocomplete guessing ahead.',
    D: AutoFixDemo,
  },
  {
    k: 'Undo',
    h: 'Your words win.',
    p: 'Rest the pointer on a fixed word to see what you typed. Undo it, or keep your spelling and Typefix remembers it.',
    D: UndoDemo,
  },
  {
    k: 'On-device AI',
    h: 'Reads the whole sentence.',
    p: 'A small language model on your Mac reads the words around a typo, so “I hafe” becomes “I have”, not “I hate”.',
    D: ContextDemo,
  },
  {
    k: 'Did you mean',
    h: 'Real words, wrong place.',
    p: 'Amber dots mark words that are spelled right but read wrong, like “eb” for “be” or “there” for “their”.',
    D: SuspectDemo,
  },
  {
    k: 'Missing spaces',
    h: 'Spaces where they belong.',
    p: 'Fast fingers run words together. “forthe” becomes “for the”, and the sentence reads like you meant it.',
    D: SpacesDemo,
  },
  {
    k: 'Grammar',
    h: 'The small stuff, handled.',
    p: 'A missing capital, a word typed twice, “a” or “an”, or “dont” without its apostrophe. Marked in yellow, fixed in a click.',
    D: GrammarDemo,
  },
  {
    k: 'Personal dictionary',
    h: 'Learns the words you use.',
    p: 'Leave a word as typed in three messages and Typefix adds it to your dictionary. Names, products and slang stop getting flagged.',
    D: LearnDemo,
  },
  {
    k: 'Every app',
    h: 'Works where you write.',
    p: 'Mail, Notes, Safari, Word, Slack, Claude, Codex. If you can type in it, Typefix checks it.',
    D: AppsDemo,
  },
  {
    k: 'Private',
    h: 'Nothing leaves your Mac.',
    p: 'The dictionaries and the AI model run on your Mac. No account and no cloud, so it works on a plane too.',
    D: PrivateDemo,
  },
];

export default function FeatureCarousel() {
  const track = useRef<HTMLDivElement>(null);
  const [edge, setEdge] = useState<{ start: boolean; end: boolean }>({ start: true, end: false });
  const [cur, setCur] = useState(0);

  useEffect(() => {
    const el = track.current;
    if (!el) return;
    const on = () => {
      setEdge({ start: el.scrollLeft < 8, end: el.scrollLeft + el.clientWidth > el.scrollWidth - 8 });
      const card = el.querySelector<HTMLElement>('.fc-card');
      if (card) setCur(Math.round(el.scrollLeft / (card.offsetWidth + 20)));
    };
    on();
    el.addEventListener('scroll', on, { passive: true });
    window.addEventListener('resize', on);
    return () => {
      el.removeEventListener('scroll', on);
      window.removeEventListener('resize', on);
    };
  }, []);

  const page = (dir: number) => {
    const el = track.current;
    if (!el) return;
    const card = el.querySelector<HTMLElement>('.fc-card');
    const step = card ? card.offsetWidth + 20 : el.clientWidth * 0.8;
    el.scrollBy({ left: dir * step, behavior: 'smooth' });
  };
  const go = (i: number) => {
    const el = track.current;
    const card = el?.querySelector<HTMLElement>('.fc-card');
    if (el && card) el.scrollTo({ left: i * (card.offsetWidth + 20), behavior: 'smooth' });
  };

  return (
    <div className="fc">
      <div className="fc-track no-scrollbar" ref={track} role="list">
        {CARDS.map(({ k, h, p, D }) => (
          <article key={h} className="fc-card" role="listitem">
            <div className="fc-text">
              <p className="fc-k">{k}</p>
              <h3>{h}</h3>
              <p className="fc-p">{p}</p>
            </div>
            <div className="fc-demo">
              <D />
            </div>
          </article>
        ))}
      </div>
      <div className="wrap fc-ctrl">
        <div className="fc-dots" aria-hidden="true">
          {CARDS.map((c, i) => (
            <button key={c.h} tabIndex={-1} className={i === cur ? 'on' : ''} onClick={() => go(i)} />
          ))}
        </div>
        <button className="fc-btn" aria-label="Previous" onClick={() => page(-1)} disabled={edge.start}><ChevronLeft size={20} strokeWidth={2.4} /></button>
        <button className="fc-btn" aria-label="Next" onClick={() => page(1)} disabled={edge.end}><ChevronRight size={20} strokeWidth={2.4} /></button>
      </div>
    </div>
  );
}
