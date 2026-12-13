// Checks that toppings stay visible on the surfaces they sit on.
//
//   node design/glyphs/edge-check.mjs     (after build.mjs; needs Playwright, see render.mjs)
//
// Method. Each vessel fill is drawn on a placemat and the main colors under each
// slot are sampled; these are the backgrounds. Each topping is drawn alone at
// 96 px; for every pixel on its outline, the outline "passes" a background when
// some opaque pixel within 3 px reaches 3:1 contrast with it (the WCAG non-text
// ratio). A topping passes a background when at least half its outline passes.
//
// Rules (exit 1 if broken):
//   1. Every topping passes on the darkest dark-mode placemat. A topping that
//      cannot must get the light rim (RIMMED in build.mjs).
//   2. Every rimmed topping passes on every dark background (luminance < 0.2):
//      dark broths and sauces, coffee, ube and the dark-mode placemats.
// Mid-tone toppings on mid-tone fills (pork on brown soup, chili on red sauce)
// are reported but allowed: 3:1 there would need an outline on every topping.

import { chromium } from "playwright";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const tokens = JSON.parse(readFileSync(join(HERE, "..", "tokens.json"), "utf8"));
const index = JSON.parse(readFileSync(join(HERE, "glyphs.json"), "utf8"));
const read = (f) => readFileSync(join(HERE, f), "utf8");

const lin = (c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
const lum = (hex) => {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255);
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
};
const placemats = Object.entries(tokens.placemat).filter(([id]) => !id.startsWith("_"));
const darkMats = placemats.map(([, v]) => v.dark).sort((a, b) => lum(a) - lum(b));
const darkest = darkMats[0];

const vessels = Object.entries(index.vessels).flatMap(([id, v]) =>
  v.fills.map((f) => ({ name: `${id}.${f}`, back: read(v.files[f].back), slots: v.slots })));
const toppings = Object.entries(index.toppings).map(([id, t]) => ({ id, rim: t.rim, svg: read(t.file) }));

const browser = await chromium.launch();
const page = await browser.newPage();
const result = await page.evaluate(async ({ vessels, toppings, mats }) => {
  const load = (s) => new Promise((ok) => { const i = new Image(); i.onload = () => ok(i); i.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(s); });
  const lin = (c) => { c /= 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
  const L = (r, g, b) => 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
  const ratio = (a, b) => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
  const hex = (r, g, b) => "#" + [r, g, b].map((v) => (v & 0xf8).toString(16).padStart(2, "0")).join("").toUpperCase();

  // Backgrounds: colors covering at least 20% of a slot's box, vessel on each placemat given.
  const bgs = {};
  const cv = document.createElement("canvas"); cv.width = cv.height = 200;
  const x = cv.getContext("2d", { willReadFrequently: true });
  for (const v of vessels) {
    const img = await load(v.back);
    for (const mat of mats) {
      x.clearRect(0, 0, 200, 200); x.fillStyle = mat; x.beginPath(); x.arc(100, 100, 96, 0, 7); x.fill(); x.drawImage(img, 0, 0, 200, 200);
      v.slots.forEach((s, i) => {
        const h = 24 * s.scale;
        const d = x.getImageData(Math.round(s.x - h), Math.round(s.y - h), Math.round(2 * h), Math.round(2 * h)).data;
        const count = {}; let total = 0;
        for (let j = 0; j < d.length; j += 4) if (d[j + 3] >= 250) { const q = hex(d[j], d[j + 1], d[j + 2]); count[q] = (count[q] || 0) + 1; total++; }
        for (const [q, n] of Object.entries(count)) if (n / total >= 0.2) (bgs[q] ||= new Set()).add(`${v.name} slot ${i}`);
      });
    }
  }

  // Toppings: outline pass rate against each background.
  const S = 96;
  const tc = document.createElement("canvas"); tc.width = tc.height = S;
  const t = tc.getContext("2d", { willReadFrequently: true });
  const rates = {};
  for (const tp of toppings) {
    const img = await load(tp.svg);
    t.clearRect(0, 0, S, S); t.drawImage(img, 0, 0, S, S);
    const d = t.getImageData(0, 0, S, S).data;
    const A = (i, j) => (i < 0 || j < 0 || i >= S || j >= S ? 0 : d[(j * S + i) * 4 + 3]);
    const outline = [];
    for (let j = 0; j < S; j++) for (let i = 0; i < S; i++) {
      if (A(i, j) < 128 || (A(i - 1, j) >= 128 && A(i + 1, j) >= 128 && A(i, j - 1) >= 128 && A(i, j + 1) >= 128)) continue;
      const near = [];
      for (let dj = -3; dj <= 3; dj++) for (let di = -3; di <= 3; di++) {
        if (A(i + di, j + dj) >= 200) { const o = ((j + dj) * S + i + di) * 4; near.push(L(d[o], d[o + 1], d[o + 2])); }
      }
      outline.push(near);
    }
    rates[tp.id] = {};
    for (const q of Object.keys(bgs)) {
      const bl = L(parseInt(q.slice(1, 3), 16), parseInt(q.slice(3, 5), 16), parseInt(q.slice(5, 7), 16));
      rates[tp.id][q] = outline.filter((near) => near.some((l) => ratio(l, bl) >= 3)).length / outline.length;
    }
  }
  return { bgs: Object.fromEntries(Object.entries(bgs).map(([q, s]) => [q, [...s]])), rates };
}, { vessels, toppings, mats: [darkest, darkMats[darkMats.length - 1]] });
await browser.close();

// The darkest placemat itself, sampled exactly, is rule 1's background.
const quant = (h) => "#" + [1, 3, 5].map((i) => (parseInt(h.slice(i, i + 2), 16) & 0xf8).toString(16).padStart(2, "0")).join("").toUpperCase();
const darkestQ = quant(darkest);
const darkBgs = Object.keys(result.bgs).filter((q) => lum(q) < 0.2);
const PASS = 0.5;
const errors = [], notes = [];
if (!result.bgs[darkestQ]) errors.push(`the darkest dark placemat ${darkest} was not sampled; rule 1 did not run`);
for (const tp of toppings) {
  const r = result.rates[tp.id];
  if (r[darkestQ] < PASS) errors.push(`${tp.id}: fails on the darkest dark placemat ${darkest} (${r[darkestQ].toFixed(2)}); add it to RIMMED`);
  if (tp.rim) {
    for (const q of darkBgs) if (r[q] < PASS) errors.push(`${tp.id}: rimmed but fails on ${q} (${result.bgs[q][0]})`);
  } else {
    const fails = darkBgs.filter((q) => r[q] < PASS);
    if (fails.length) notes.push(`${tp.id}: mid-tone, below 3:1 on ${fails.length} of ${darkBgs.length} dark fills`);
  }
}
const rimmed = toppings.filter((t) => t.rim).length;
console.log(`${toppings.length} toppings (${rimmed} rimmed) x ${Object.keys(result.bgs).length} backgrounds, ${darkBgs.length} dark`);
if (process.argv.includes("--verbose")) notes.forEach((n) => console.log("  note " + n));
else if (notes.length) console.log(`  ${notes.length} mid-tone toppings fall below 3:1 on some mid-dark fills (allowed; --verbose lists them)`);
errors.forEach((e) => console.log("  FAIL " + e));
process.exit(errors.length ? 1 : 0);
