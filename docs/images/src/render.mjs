// Draws every picture of Typefix from its source in this folder. See README.md here for how to run it.
//   node docs/images/src/render.mjs            everything
//   node docs/images/src/render.mjs icon hero  only these
import { chromium } from "playwright";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const src = dirname(fileURLToPath(import.meta.url));
const root = join(src, "../../..");
const assets = join(root, "app/Typefix/Assets.xcassets");

// icon.svg is the master, in a 512 grid. Its insides, without the <svg> around them:
const icon = readFileSync(join(src, "icon.svg"), "utf8").replace(/^<svg[^>]*>/, "").replace(/<\/svg>\s*$/, "");
const mark = "M72 292C92 236 118 236 138 292S184 348 204 292S250 236 268 292L300 356Q312 378 326 356L438 168";
// At 16 px two waves blur into each other, so the smallest icon has one, and a heavier line.
const markTiny = "M84 296C112 214 156 214 186 292L222 366Q236 392 252 366L428 142";
// While Typefix is paused the menu bar shows the squiggle without its tick.
const markOff = "M72 292C92 236 118 236 138 292S184 348 204 292S250 236 270 292S316 348 336 292S382 236 402 292";

const svg = (w, h, inner) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}">${inner}</svg>`;

/** The icon without the soft light and the shadow, which only smudge a small size. */
const small = (d, line, edge) => `<defs>
  <linearGradient id="fill" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FF7A5C"/><stop offset="1" stop-color="#E9301F"/></linearGradient>
  <linearGradient id="edge" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".55"/><stop offset=".4" stop-color="#fff" stop-opacity=".05"/><stop offset="1" stop-color="#fff" stop-opacity=".2"/></linearGradient></defs>
  <rect width="512" height="512" rx="116" fill="url(#fill)"/>
  <rect x="${edge / 2}" y="${edge / 2}" width="${512 - edge}" height="${512 - edge}" rx="${116 - edge / 2}" fill="none" stroke="url(#edge)" stroke-width="${edge}"/>
  <path d="${d}" fill="none" stroke="#fff" stroke-width="${line}" stroke-linecap="round" stroke-linejoin="round"/>`;

/** Apple's macOS grid: the tile is 824 of 1024 px, and a little larger in the smallest sizes. */
function appIcon(px) {
  const [margin, inner] =
    px === 16 ? [1, small(markTiny, 62, 18)]
    : px === 32 ? [2, small(mark, 52, 12)]
    : px === 64 ? [6, small(mark, 48, 8)]
    : [(px * 100) / 1024, icon];
  return svg(px, px, `<g transform="translate(${margin} ${margin}) scale(${(px - 2 * margin) / 512})">${inner}</g>`);
}

/** Black on clear, 20 x 16 pt with an 18 pt wide mark: macOS colours it for the menu bar. */
function menuBarIcon(d) {
  const scale = 16 / 366;
  return svg(20, 16, `<g transform="translate(10 8) scale(${scale}) translate(-255 -268)">
    <path d="${d}" fill="none" stroke="#000" stroke-width="${2 / scale}" stroke-linecap="round" stroke-linejoin="round"/></g>`);
}

const browser = await chromium.launch();

async function draw(content, width, height, scale, path) {
  const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: scale });
  await page.setContent(`<style>*{margin:0}svg{display:block}</style>${content}`);
  await page.screenshot({ path, omitBackground: true });
  await page.close();
}

async function shoot(name, width, height, scale, path) {
  const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: scale });
  await page.goto(`file://${join(src, name)}`);
  await page.screenshot({ path, omitBackground: true });
  await page.close();
}

const jobs = {
  async icon() {
    for (const [name, px] of [["16x16", 16], ["16x16@2x", 32], ["32x32", 32], ["32x32@2x", 64], ["128x128", 128],
      ["128x128@2x", 256], ["256x256", 256], ["256x256@2x", 512], ["512x512", 512], ["512x512@2x", 1024]])
      await draw(appIcon(px), px, px, 1, join(assets, `AppIcon.appiconset/icon_${name}.png`));
  },
  async menubar() {
    for (const [name, d] of [["MenuBarIcon", mark], ["MenuBarIconOff", markOff]])
      for (const scale of [1, 2])
        await draw(menuBarIcon(d), 20, 16, scale, join(assets, `${name}.imageset/${name}${scale === 2 ? "@2x" : ""}.png`));
  },
  hero: () => shoot("hero.html", 1280, 700, 2, join(root, "docs/images/hero.png")),
  marks: () => shoot("marks.html", 1280, 452, 2, join(root, "docs/images/marks.png")),
  how: () => shoot("how-it-works.html", 1280, 530, 2, join(root, "docs/images/how-it-works.png")),
  social: () => shoot("social-preview.html", 1280, 640, 1, join(root, "docs/images/social-preview.png")),
  async dmg() {
    // Finder takes both sizes from one TIFF
    const work = mkdtempSync(join(tmpdir(), "typefix-dmg-"));
    for (const scale of [1, 2]) await shoot("dmg.html", 640, 400, scale, join(work, `${scale}.png`));
    execFileSync("sips", ["-s", "dpiWidth", "144", "-s", "dpiHeight", "144", join(work, "2.png")], { stdio: "ignore" });
    execFileSync("tiffutil", ["-cathidpicheck", join(work, "1.png"), join(work, "2.png"),
      "-out", join(root, "scripts/dmg/background.tiff")], { stdio: "ignore" });
    rmSync(work, { recursive: true });
  },
  async demo() {
    const work = mkdtempSync(join(tmpdir(), "typefix-demo-"));
    const page = await browser.newPage({ viewport: { width: 1200, height: 440 } });
    await page.goto(`file://${join(src, "demo.html")}`);
    const end = await page.evaluate(() => window.TEND);
    for (let i = 0, t = 0; t <= end; t += 1 / 15, i++) {
      await page.evaluate((t) => render(t), t);
      await page.screenshot({ path: join(work, `${String(i).padStart(4, "0")}.png`) });
    }
    const frames = ["-y", "-loglevel", "error", "-framerate", "15", "-i", join(work, "%04d.png")];
    execFileSync("ffmpeg", [...frames, "-vf", "palettegen=stats_mode=full", join(work, "palette.png")]);
    execFileSync("ffmpeg", [...frames, "-i", join(work, "palette.png"), "-lavfi",
      "[0]tpad=stop_mode=clone:stop_duration=1.5[v];[v][1]paletteuse=dither=none:diff_mode=rectangle",
      "-loop", "0", join(root, "docs/images/demo.gif")]);
    rmSync(work, { recursive: true });
  },
};

const chosen = process.argv.slice(2);
for (const name of chosen.length ? chosen : Object.keys(jobs)) {
  if (!jobs[name]) throw new Error(`no picture called "${name}": ${Object.keys(jobs).join(", ")}`);
  await jobs[name]();
  console.log(`drew ${name}`);
}
await browser.close();
