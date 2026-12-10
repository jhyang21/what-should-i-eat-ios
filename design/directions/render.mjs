// Renders PNG boards for the three visual directions.
// Usage (from design/directions):  npm install && npx playwright install chromium && node render.mjs [a b c]
// Writes:
//   out/<id>-board.png            four screens, light + dark (1x)
//   out/<id>-imagery.png          the direction's imagery system section (1x)
//   out/<id>/<nn-screen-mode>.png each screen alone at 393x852 @2x
//   out/<id>/reveal-<ms>.png      frames of the reveal moment (animations paused at that time)
//   out/<id>/reveal-reduced.png   the reveal with prefers-reduced-motion
//   out/compare.png               the comparison page
import { chromium } from "playwright";
import { mkdirSync, existsSync } from "node:fs";
import { resolve, dirname } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "./build.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const out = resolve(here, "out");
const ids = process.argv.slice(2).filter((a) => /^[abc]$/.test(a));
const DIRS = ids.length ? ids : ["a", "b", "c"];
const FRAMES = [120, 320, 520, 760, 1400];

let failed = 0;
for (const id of DIRS) {
  const r = build(id);
  if (r.fails) { console.error(`${id}: ${r.fails} contrast pair(s) fail; see ${id}/contrast.md`); failed++; }
}

const browser = await chromium.launch();
async function open(url, opts = {}) {
  const ctx = await browser.newContext({ viewport: { width: 1900, height: 1200 }, deviceScaleFactor: opts.scale || 1, reducedMotion: opts.reduced ? "reduce" : "no-preference" });
  const page = await ctx.newPage();
  page.on("pageerror", (e) => { console.error(`page error (${url}): ${e.message}`); failed++; });
  page.on("console", (m) => { if (m.type() === "error") console.error(`console (${url}): ${m.text()}`); });
  await page.goto(url, { waitUntil: "load" });
  await page.waitForSelector("body[data-ready='1']", { timeout: 20000 });
  await page.evaluate(() => document.fonts.ready);
  await page.evaluate(() => Promise.all([...document.images].map((i) => i.complete ? 0 : new Promise((r) => (i.onload = i.onerror = r)))));
  return { ctx, page };
}

async function revealAt(page, ms) {
  await page.evaluate(() => window.playReveal());
  await page.waitForFunction(() => document.querySelector("#demo.revealed"), null, { timeout: 5000 });
  await page.evaluate((t) => {
    for (const a of document.getAnimations()) { a.pause(); a.currentTime = t; }
  }, ms);
  await page.waitForTimeout(60);
}

for (const id of DIRS) {
  const file = resolve(here, id, "index.html");
  if (!existsSync(file)) { console.log(`skip ${id}: no index.html`); continue; }
  const url = pathToFileURL(file).href;
  mkdirSync(resolve(out, id), { recursive: true });

  // boards at 1x
  {
    const { ctx, page } = await open(url);
    await page.locator("#board").screenshot({ path: resolve(out, `${id}-board.png`) });
    const img = page.locator("[data-capture='imagery']");
    if (await img.count()) await img.screenshot({ path: resolve(out, `${id}-imagery.png`) });
    await ctx.close();
  }
  // single screens + reveal frames at 2x
  {
    const { ctx, page } = await open(url, { scale: 2 });
    const shots = await page.locator(".phone[data-shot]").all();
    for (const s of shots) {
      const name = await s.getAttribute("data-shot");
      await s.screenshot({ path: resolve(out, id, `${name}.png`) });
    }
    for (const ms of FRAMES) {
      await revealAt(page, ms);
      await page.locator("#demo").screenshot({ path: resolve(out, id, `reveal-${String(ms).padStart(4, "0")}.png`) });
    }
    await ctx.close();
  }
  // reduced motion: the reveal should simply be there after a short fade
  {
    const { ctx, page } = await open(url, { scale: 1, reduced: true });
    await page.evaluate(() => window.playReveal());
    await page.waitForTimeout(700);
    await page.locator("#demo").screenshot({ path: resolve(out, id, "reveal-reduced.png") });
    await ctx.close();
  }
  console.log(`${id}: rendered`);
}

const compare = resolve(here, "index.html");
if (existsSync(compare)) {
  const { ctx, page } = await open(pathToFileURL(compare).href);
  await page.screenshot({ path: resolve(out, "compare.png"), fullPage: true });
  await ctx.close();
  console.log("compare: rendered");
}
await browser.close();
process.exit(failed ? 1 : 0);
