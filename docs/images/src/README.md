# Pictures and icons

Everything Typefix looks like is drawn from the files here:

| Source | Makes |
|---|---|
| `icon.svg` | The app icon, the master drawing. All sizes go to `app/Typefix/Assets.xcassets/AppIcon.appiconset` |
| the mark in `render.mjs` | The menu bar icon, on and paused, in `Assets.xcassets/MenuBarIcon*.imageset` |
| `hero.html`, `marks.html`, `how-it-works.html` | The pictures in the README |
| `demo.html` | `demo.gif`, an illustration of Typefix in a note, not a screen recording |
| `social-preview.html` | `social-preview.png`, for the repository's Settings > General > Social preview |
| `dmg.html` | `scripts/dmg/background.tiff`, behind the icons in the DMG |

The 16 px icon has one wave instead of two and a heavier line, and the 32 and 64 px icons leave out the shadow, so
the mark stays readable.

To draw them again, on a Mac (they use the system font) with ffmpeg and Playwright:

```bash
npm install --no-save --prefix docs/images/src playwright
npx --prefix docs/images/src playwright install chromium
node docs/images/src/render.mjs            # everything
node docs/images/src/render.mjs icon hero  # only these
```

## Colours

Coral is the brand. The four marks say something about a word. Keep them apart: **nothing around a word is coral**,
because next to a red wave it would read as one more error.

| | Light | Dark | For |
|---|---|---|---|
| Icon | `#FF7A5C` to `#E9301F` | the same | The icon's background |
| Coral | `#D63C1E` | `#D63C1E`, symbols `#FF8A6E` | Buttons, switches, the chosen tab, symbols |
| Fixed | `#2464E8` | `#4C8DFF` | The blue line, and the fix Typefix suggests |
| Typo | `#E0123C` | `#FF4F6B` | The red wave. Cooler than the coral on purpose |
| Wrong word | system orange | system orange | Amber dots |
| Grammar | `#D99A00` | `#FFCC00` | The yellow wave |

The app's colours are in `Assets.xcassets`, each with a stronger version for Increase Contrast, and
`app/Typefix/UI/Brand.swift` says what each is for.
