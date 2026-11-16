# Typefix website

The one-page site for Typefix: hero, features, use cases and an open-source section, with a footer and no nav bar.
Astro + React islands + Motion, static output, set up the same way as the Hem site so they can share habits.
Light mode only, on purpose.

## Run it

```bash
cd website
npm install
npm run dev      # http://localhost:4321
npm run build    # outputs to dist/
```

## Change things without touching layout

- `src/data/site.ts`: the repository, download and issue links, license and requirements. Downloads point at the
  latest GitHub Release. `asset()` prefixes files in `public/` with the base path the site is served from.
- `public/icon*.png`, `public/favicon.png`, `public/apple-touch-icon.png`: made from the app icon in `app/Typefix/Assets.xcassets`.
- `public/og.png`: the image shown when the link is shared.

## How the animations work

Every demo runs on one clock (`useClock` in `src/islands/kit.tsx`) that only ticks while the demo is on screen, and loops.
Everything a demo shows is worked out from that one number, so a demo can be paused, looped and reasoned about.

- `kit.tsx` has the shared pieces: `Word` (a word with Typefix's underlines that morphs into its fix), `plan` / `view` (typing a sentence word by word),
  the app's glass cards (`SuggestCard`, `FixedCard`), the pointer, and `Stage` (draws a demo at a fixed size and scales it to fit).
- Underline colours match the app: red wave for spelling, amber dots for "Did you mean", yellow wave for grammar, the accent line for a fix.
- `src/islands/demos/*`: one file per feature card. `FeatureCarousel.tsx` lists the cards and their copy.
- `src/islands/UseCases.tsx`: the five use cases and their scenes. `HeroDemo.tsx`: the Mail window in the hero.
- With "Reduce motion" turned on, each demo shows a still frame instead.

## Deploy

GitHub Pages, from `.github/workflows/pages.yml`, on every push to `main` that touches `website/`. The site is served
at `https://alexanderhnj.github.io/typefix/`, so `astro.config.mjs` sets `base: '/typefix'`. With a custom domain
later, set `site` to the domain, drop `base`, and add `public/CNAME`.
