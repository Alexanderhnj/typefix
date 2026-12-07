# demo.gif

`demo.html` is an illustration of Typefix in a note (typed words, an automatic fix, the ⌃⌥W word card), not a
screen recording. To render it again, with Playwright and ffmpeg installed:

```bash
mkdir -p /tmp/frames && node -e '
const { chromium } = require("playwright");
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 1200, height: 440 } });
  await p.goto("file://" + process.argv[1]);
  const end = await p.evaluate(() => window.TEND);
  for (let i = 0, t = 0; t <= end; t += 1 / 15, i++) {
    await p.evaluate(t => render(t), t);
    await p.screenshot({ path: `/tmp/frames/${String(i).padStart(4, "0")}.png` });
  }
  await b.close();
})();' "$PWD/docs/images/src/demo.html"
ffmpeg -y -framerate 15 -i /tmp/frames/%04d.png -vf palettegen=stats_mode=full /tmp/pal.png
ffmpeg -y -framerate 15 -i /tmp/frames/%04d.png -i /tmp/pal.png \
  -lavfi "[0]tpad=stop_mode=clone:stop_duration=1.5[v];[v][1]paletteuse=dither=none:diff_mode=rectangle" \
  -loop 0 docs/images/demo.gif
```
