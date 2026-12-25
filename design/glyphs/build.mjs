// Plateful glyph system: builds every vessel and topping SVG, the index the app
// reads (glyphs.json), the dish-map schema, and the contact sheet page.
//
//   node design/glyphs/build.mjs          write everything
//   node design/glyphs/build.mjs --check  fail if any output is stale
//
// No dependencies. Inks come from design/tokens.json (glyphInk), so a color
// change there flows into every SVG. The grid and layering rules are in
// design/glyphs/README.md.

import { readFileSync, writeFileSync, mkdirSync, readdirSync, rmSync, existsSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const DESIGN = join(HERE, "..");
const tokens = JSON.parse(readFileSync(join(DESIGN, "tokens.json"), "utf8"));
const INK = tokens.glyphInk;
const CHECK = process.argv.includes("--check");

// ------------------------------------------------------------------ drawing helpers

const k = (name) => {
  if (!INK[name]) throw new Error(`unknown ink ${name}`);
  return INK[name];
};
const n = (v) => +v.toFixed(2);
const attrs = (extra) => (extra ? " " + extra : "");
const c = (cx, cy, r, f, extra) => `<circle cx="${n(cx)}" cy="${n(cy)}" r="${n(r)}" fill="${k(f)}"${attrs(extra)}/>`;
const e = (cx, cy, rx, ry, f, extra) => `<ellipse cx="${n(cx)}" cy="${n(cy)}" rx="${n(rx)}" ry="${n(ry)}" fill="${k(f)}"${attrs(extra)}/>`;
const p = (d, f, extra) => `<path d="${d}" fill="${k(f)}"${attrs(extra)}/>`;
const s = (d, col, w, extra) =>
  `<path d="${d}" fill="none" stroke="${k(col)}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"${attrs(extra)}/>`;
const g = (t, inner) => `<g transform="${t}">${inner}</g>`;
const at = (x, y, r = 0, sc = 1) => `translate(${n(x)} ${n(y)})${r ? ` rotate(${r})` : ""}${sc !== 1 ? ` scale(${sc})` : ""}`;
const shadow = (cx, cy, rx, ry) => e(cx, cy, rx, ry, "ink", 'opacity=".13"');
const rr = (x, y, w, h, r, f, extra) =>
  `<rect x="${n(x)}" y="${n(y)}" width="${n(w)}" height="${n(h)}" rx="${n(r)}" fill="${k(f)}"${attrs(extra)}/>`;

// A wobbly blob around (0,0): radius r, `bumps` lobes, deterministic.
const blob = (r, bumps, wobble = 0.18, phase = 0) => {
  const pts = [];
  const N = bumps * 2;
  for (let i = 0; i < N; i++) {
    const a = phase + (i / N) * Math.PI * 2;
    const rr2 = r * (i % 2 ? 1 - wobble : 1 + wobble * 0.4);
    pts.push([Math.cos(a) * rr2, Math.sin(a) * rr2]);
  }
  let d = `M${n(pts[0][0])} ${n(pts[0][1])}`;
  for (let i = 0; i < N; i++) {
    const a = pts[i], b = pts[(i + 1) % N];
    const m = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2];
    d += `Q${n(a[0])} ${n(a[1])} ${n(m[0])} ${n(m[1])}`;
  }
  return d + "Z";
};
const zig = (x0, x1, y, amp, steps) => {
  let d = `M${x0} ${y}`;
  const dx = (x1 - x0) / steps;
  for (let i = 1; i <= steps; i++) d += `L${n(x0 + dx * i)} ${n(y + (i % 2 ? -amp : amp))}`;
  return d;
};
const wave = (x0, x1, y, amp, steps) => {
  let d = `M${x0} ${y}`;
  const dx = (x1 - x0) / steps;
  for (let i = 0; i < steps; i++) d += `q${n(dx / 2)} ${i % 2 ? amp : -amp} ${n(dx)} 0`;
  return d;
};

// ------------------------------------------------------------------ toppings
// Each topping is drawn in a 48 x 48 box centred on (0,0): x and y from -24 to 24.
// Rules: one or two solid colors, a dark ink edge only where the food would
// vanish on rice or china, no outlines for the sake of outlines, nothing thinner
// than 2.5 units (about 0.6 pt in a 44 pt glyph).

const leaf = (x, y, r, sc, col, vein = true) =>
  g(at(x, y, r, sc), p("M-12 0C-6-9 6-9 12 0C6 9-6 9-12 0Z", col) + (vein ? s("M-8 0H8", "ink", 1.4, 'opacity=".18"') : ""));
const ring = (x, y, r, col, w) => `<circle cx="${x}" cy="${y}" r="${r}" fill="none" stroke="${k(col)}" stroke-width="${w}"/>`;
const crumble = (col, pts) =>
  pts.map(([x, y, r]) => c(x, y, r, col)).join("") +
  pts.slice(0, 5).map(([x, y]) => c(x + 2.4, y + 2, 1.8, "ink", 'opacity=".22"')).join("");
const drizzle = (col, under) =>
  (under ? s("M-20 -8C-12 -18 -6 6 2 -6S14 2 20 -10", under, 7, 'opacity=".45"') + s("M-16 10C-8 0 0 18 8 6S16 14 21 4", under, 7, 'opacity=".45"') : "") +
  s("M-20 -8C-12 -18 -6 6 2 -6S14 2 20 -10", col, 4.5) + s("M-16 10C-8 0 0 18 8 6S16 14 21 4", col, 4.5);
const dollop = (col, edge, swirl) =>
  e(0, 10, 19, 7, "ink", 'opacity=".12"') +
  p("M-18 8C-22 -2 -12 -6 -8 -8C-8 -16 4 -20 8 -12C16 -14 22 -4 18 4C22 10 14 14 6 13C0 16 -12 15 -18 8Z", col, edge ? `stroke="${k(edge)}" stroke-width="1.6"` : "") +
  (swirl ? s("M-10 2C-4 -6 6 -6 10 0", swirl, 2.2, 'opacity=".5"') : "");
const pool = (col, hi) =>
  g("scale(1 .8)", p(blob(20, 9, 0.05, 0.2), col)) + e(-6, -5, 7, 2.6, hi, 'opacity=".55" transform="rotate(-12 -6 -5)"');
const cube = (x, y, sz, top, side, r = 0) =>
  g(at(x, y, r), rr(-sz / 2, -sz / 2, sz, sz, sz * 0.22, side) + rr(-sz / 2, -sz / 2, sz, sz * 0.62, sz * 0.22, top));

/** Two heads on stems: broccoli and cauliflower. */
const florets = (stem, stemInk, head, lit, lights, edge) =>
  [[-9, -2, -12, 1], [11, 6, 14, 0.85]].map(([x, y, r, sc]) => g(at(x, y, r, sc), p(stem, stemInk) +
    [[-8, 0, 6], [8, 0, 6], [-4, -7, 7], [5, -7, 6.5], [0, 0, 6.5]].map(([dx, dy, q]) => c(dx, dy, q, head, edge)).join("") +
    lights.map(([dx, dy, q]) => c(dx, dy, q, lit)).join(""))).join("");

const TOPPINGS = {
  // ---- proteins
  ground_beef: { name: "Ground beef", group: "protein",
    draw: () => crumble("beef", [[-14, 2, 6.5], [-5, -6, 7], [6, -6, 6.5], [15, 0, 6.5], [-9, 9, 6], [3, 5, 7], [13, 10, 5.5], [-2, 15, 5]]) },
  chicken_pieces: { name: "Chicken pieces", group: "protein",
    draw: () => [[-10, -5, -12], [9, -7, 10], [0, 9, 4]].map(([x, y, r]) =>
      g(at(x, y, r), rr(-10, -7.5, 20, 15, 5.5, "chicken") + s("M-6 -2L6 -2M-6 3L6 3", "sauceBrown", 2.2, 'opacity=".55"'))).join("") },
  fried_chicken: { name: "Fried chicken", group: "protein",
    draw: () => g(at(-6, 3, 10), p(blob(13, 7, 0.16), "tofuFried") + c(-3, -3, 2, "breadCrust") + c(4, 2, 1.8, "breadCrust") + c(-1, 6, 1.6, "breadCrust")) +
      g(at(10, -6, -20), p(blob(10, 6, 0.18, 0.4), "curry") + c(2, -1, 1.8, "breadCrust") + c(-3, 3, 1.6, "breadCrust")) },
  beef_slices: { name: "Beef slices", group: "protein",
    draw: () => [[-4, -6, -14], [4, 7, 10]].map(([x, y, r]) =>
      g(at(x, y, r), e(0, 0, 18, 7.5, "beef") + s("M-11 -1H11", "porkFat", 2.2, 'opacity=".55"'))).join("") },
  beef_chunks: { name: "Beef chunks", group: "protein",
    draw: () => [[-10, -6, 8], [8, -8, -6], [-2, 8, 4], [14, 8, 12]].map(([x, y, r]) => cube(x, y, 13, "beef", "sauceBrown", r)).join("") },
  chashu: { name: "Pork chashu", group: "protein",
    draw: () => g(at(-6, 2), c(0, 0, 15, "sauceBrown") + c(0, 0, 12.5, "porkFat") + c(0, 0, 9, "pork") + s("M-4 -3C0 -6 5 -2 3 2", "porkFat", 2.4)) +
      g(at(11, -9), c(0, 0, 10, "sauceBrown", 'opacity=".9"') + c(0, 0, 8, "porkFat") + c(0, 0, 5.5, "pork")) },
  pulled_pork: { name: "Pulled pork", group: "protein",
    draw: () => [["M-18 -4C-10 -10 -2 -6 4 -10", "pork"], ["M-14 4C-6 -2 4 2 12 -4", "sauceBrown"], ["M-8 12C0 6 8 10 18 4", "pork"], ["M2 -14C8 -16 14 -12 18 -14", "sauceBrown"], ["M-20 10C-16 6 -12 8 -8 4", "sauceBrown"], ["M6 14C10 10 14 14 20 12", "pork"]]
      .map(([d, col]) => s(d, col, 5)).join("") },
  bacon: { name: "Bacon", group: "protein",
    draw: () => [-7, 8].map((y) => s(wave(-20, 20, y, 4, 4), "bacon", 8) + s(wave(-18, 18, y + 0.5, 3.6, 4), "porkFat", 2.2)).join("") },
  sausage: { name: "Sausage", group: "protein",
    draw: () => [[-11, -4], [6, -9], [2, 9], [16, 5]].map(([x, y]) => c(x, y, 8, "sausage") + c(x, y, 5.6, "pork") + c(x - 2, y - 1, 1.1, "porkFat") + c(x + 2, y + 2, 1.1, "porkFat")).join("") },
  lamb_chunks: { name: "Lamb chunks", group: "protein",
    draw: () => [[-11, -3, -8], [6, -8, 10], [3, 10, -4]].map(([x, y, r]) =>
      g(at(x, y, r), rr(-9, -8, 18, 16, 6, "lamb") + s("M-5 -3L5 -6M-5 3L5 0", "sauceBrown", 2.4, 'opacity=".8"'))).join("") },
  meatballs: { name: "Meatballs", group: "protein",
    draw: () => [[-10, 4], [9, 6], [0, -9]].map(([x, y]) => c(x, y, 9.5, "beef") + c(x - 3, y - 3.5, 2.6, "pork", 'opacity=".7"')).join("") },
  shrimp: { name: "Shrimp", group: "protein",
    draw: () => [[-2, -4, -10, 1.2]].map(([x, y, r, sc]) =>
      g(at(x, y, r, sc), s("M-9 6A10 10 0 1 1 6 8", "shrimp", 8) + s("M-4 -4l3 3M3 -8l0 4M9 -3l-3 2", "porkFat", 1.8) +
        p("M6 8C9 7 13 9 14 13C10 14 7 12 6 8Z", "crab") + p("M6 8C8 11 8 15 5 17C3 14 4 10 6 8Z", "crab"))).join("") },
  fish_fillet: { name: "Fish fillet", group: "protein",
    draw: () => g(at(0, 0, -12), p("M-22 0C-18 -12 14 -14 22 -4C24 4 14 12 -6 11C-16 10 -24 6 -22 0Z", "fish") +
      s("M-12 -5L-6 7M-2 -7L4 8M8 -7L13 6", "breadCrust", 2.6, 'opacity=".7"')) },
  salmon: { name: "Salmon", group: "protein",
    draw: () => [[-6, -5, -16], [7, 7, -16]].map(([x, y, r]) =>
      g(at(x, y, r), rr(-16, -7, 32, 14, 5, "salmon") + s("M-9 -6L-13 6M-1 -6L-5 6M7 -6L3 6", "porkFat", 2, 'opacity=".75"'))).join("") },
  tuna: { name: "Tuna", group: "protein",
    draw: () => [[-7, -2], [5, 6], [10, -9], [-6, 12]].map(([x, y], i) => cube(x, y, 12, "tuna", "sauceRed", i * 7 - 8)).join("") },
  calamari: { name: "Calamari", group: "protein",
    draw: () => [[-9, -4, 8.5], [8, -7, 7.5], [2, 9, 8]].map(([x, y, r]) => ring(x, y, r, "tofuFried", 5) + ring(x, y, r - 2.6, "breadCrust", 1.2)).join("") },
  tofu_cubes: { name: "Tofu", group: "protein",
    draw: () => [[-10, -6], [7, -8], [-4, 8], [13, 7]].map(([x, y], i) => cube(x, y, 13, "tofu", "chinaDeep", i * 6 - 6)).join("") },
  fried_tofu: { name: "Fried tofu", group: "protein",
    draw: () => [[-10, -6], [7, -8], [-4, 8], [13, 7]].map(([x, y], i) => cube(x, y, 13, "tofuFried", "breadCrust", i * 6 - 6)).join("") },
  fried_egg: { name: "Fried egg", group: "protein",
    draw: () => p("M-22 2C-25 -10 -12 -19 -4 -17C2 -24 18 -21 20 -12C27 -8 25 6 18 9C17 18 4 20 -4 16C-14 20 -24 14 -22 2Z", "eggWhite", `stroke="${k("chinaDeep")}" stroke-width="1.4"`) +
      c(-1, -1, 9.5, "yolk") + c(-4.5, -4.5, 2.8, "eggWhite", 'opacity=".75"') },
  soft_egg: { name: "Soft egg", group: "protein",
    draw: () => [[-9, 0, -10], [10, 2, 12]].map(([x, y, r]) =>
      g(at(x, y, r), e(0, 0, 11, 13, "eggWhite", `stroke="${k("chinaDeep")}" stroke-width="1.4"`) + c(0, 1, 6.5, "curry") + c(0, 1, 4.5, "yolk"))).join("") },
  fritter: { name: "Fritter", group: "bread",
    draw: () => [[-10, 5, 10, 0.1], [10, 6, 9.5, 0.7], [0, -9, 10, 0.4]].map(([x, y, r, turn]) =>
      g(at(x, y), p(blob(r, 8, 0.16, turn), "breadCrust") + p(blob(r - 1.8, 8, 0.14, turn), "tofuFried", 'transform="translate(-.8 -1)"') +
        e(-3, -4, 3, 1.8, "potato", 'opacity=".8"') + c(3, 2, 1.4, "breadCrust") + c(-2, 3, 1.3, "breadCrust"))).join("") },
  rice_balls: { name: "Rice cakes", group: "bread",
    draw: () => [[-10, 7, -4], [11, 8, 5], [0, -7, 0]].map(([x, y, r]) =>
      g(at(x, y, r), p("M-12 4C-13 -5 -7 -9 0 -9S13 -5 12 4C12 7 9 8 0 8S-12 7 -12 4Z", "rice", `stroke="${k("chinaDeep")}" stroke-width="1.6"`) +
        p("M-11 3C-6 6 6 6 11 3C11 6 8 7 0 7S-11 6 -11 3Z", "riceShade") + e(-4, -4.5, 3.6, 1.7, "eggWhite"))).join("") },
  beans: { name: "Beans", group: "protein",
    draw: () => [[-14, -2], [-8, -9], [-1, -4], [6, -10], [12, -3], [-12, 6], [-4, 4], [4, 3], [14, 5], [-6, 12], [2, 11], [9, 12], [17, -9]]
      .map(([x, y], i) => e(x, y, 4.4, 3.2, "beansBlack", `transform="rotate(${i * 37} ${x} ${y})"`) + c(x - 1.4, y - 1, 1, "porkFat", 'opacity=".5"')).join("") },
  chickpeas: { name: "Chickpeas", group: "protein",
    draw: () => [[-12, -4], [-3, -10], [7, -7], [15, 0], [-8, 6], [2, 3], [10, 10], [-1, 13], [-16, 8]]
      .map(([x, y]) => c(x, y, 5.2, "chickpea") + s(`M${x - 1} ${y - 4}C${x + 2} ${y - 2} ${x + 2} ${y + 2} ${x - 1} ${y + 4}`, "breadCrust", 1.3, 'opacity=".7"')).join("") },
  lentils: { name: "Lentils", group: "protein",
    draw: () => [[-15, -1, 10], [-8, -9, -20], [1, -6, 30], [10, -10, 0], [16, -2, 40], [-10, 5, -35], [-1, 3, 12], [8, 2, -15], [-15, 11, 25], [-5, 12, 0], [4, 11, -30], [13, 9, 18]]
      .map(([x, y, r]) => g(at(x, y, r), e(0, 0, 5, 3.6, "breadCrust") + e(-1, -1, 2.6, 1.4, "tortilla"))).join("") },
  clams: { name: "Clams", group: "protein",
    draw: () => [[-10, 5, -14], [11, 7, 12], [1, -8, 4]].map(([x, y, r]) =>
      g(at(x, y, r), p("M-11 4C-13 -6 -6 -11 0 -11S13 -6 11 4C6 9 -6 9 -11 4Z", "porkFat", `stroke="${k("mushroom")}" stroke-width="2"`) +
        s("M0 6V-7M-4 6L-7 -5M4 6L7 -5", "mushroom", 1.8))).join("") },
  claw: { name: "Crab or lobster claw", group: "protein",
    draw: () => s("M-19 17C-16 12 -12 9 -7 7", "crab", 8) +
      p("M-11 5C-14 -8 -5 -20 10 -21C6 -15 5 -10 7 -6C11 -9 17 -11 21 -9C21 4 12 14 0 14C-5 14 -10 11 -11 5Z", "crab") +
      s("M7 -6L10 -3M11 -8L14 -5", "porkFat", 2.5) + s("M-5 1C-5 -6 -1 -12 4 -15", "porkFat", 2.6, 'opacity=".6"') },

  // ---- vegetables, herbs, fruit
  basil: { name: "Basil", group: "garnish",
    draw: () => leaf(-8, -4, -35, 1.25, "basil") + leaf(8, -2, -150, 1.15, "basil") + leaf(0, 10, 10, 1, "herb") },
  cilantro: { name: "Cilantro", group: "garnish",
    draw: () => [[-9, -5, 0], [9, -2, 40], [-1, 11, -20]].map(([x, y, r]) =>
      g(at(x, y, r), s("M0 9V0", "herb", 2.2) + c(-4.5, -1, 4.2, "herb") + c(4.5, -1, 4.2, "herb") + c(0, -6, 4.4, "herb"))).join("") },
  mint: { name: "Mint", group: "garnish",
    draw: () => [[-7, -3, -30, 1.25], [9, 4, 150, 1.15]].map(([x, y, r, sc]) =>
      g(at(x, y, r, sc), p("M-13 0C-8 -11 8 -11 13 0C8 11 -8 11 -13 0Z", "mint") + s("M-9 0H9M-4 0L-1 -5M2 0L5 -5M-4 0L-1 5M2 0L5 5", "lettuce", 1.4))).join("") },
  scallion: { name: "Scallion", group: "garnish",
    draw: () => [[-13, -6, "scallion"], [-3, -12, "scallion"], [9, -8, "onion"], [15, 3, "scallion"], [-9, 6, "scallion"], [3, 2, "scallion"], [-1, 13, "onion"], [11, 12, "scallion"]]
      .map(([x, y, col]) => ring(x, y, 4, col, 2.8) + (col === "onion" ? ring(x, y, 5.6, "scallion", 1) : "")).join("") },
  chili_slices: { name: "Chili", group: "garnish",
    draw: () => [[-11, -6], [8, -9], [-3, 8], [13, 7]].map(([x, y]) => ring(x, y, 5, "chili", 3.4) + c(x + 1, y, 1, "yolk") + c(x - 1.5, y + 1, 1, "yolk")).join("") },
  dried_chili: { name: "Dried chili", group: "garnish",
    draw: () => [[-8, -3, -30], [9, -6, 20], [1, 10, 80]].map(([x, y, r]) =>
      g(at(x, y, r), p("M-3 -10C3 -10 4 -2 3 4C2 9 0 12 -1 12C-3 9 -4 2 -4 -4C-4 -8 -4 -10 -3 -10Z", "chiliDried") + rr(-4.5, -13, 5, 4, 1.5, "herb"))).join("") },
  lime: { name: "Lime", group: "garnish",
    draw: () => g(at(0, 2, -10), p("M-20 0A20 20 0 0 0 20 0Z", "lime") + p("M-16.5 0A16.5 16.5 0 0 0 16.5 0Z", "limeFlesh") +
      s("M0 0V14M0 0L-10 11M0 0L10 11", "lime", 1.6)) },
  lemon: { name: "Lemon", group: "garnish",
    draw: () => g(at(0, 2, -10), p("M-20 0A20 20 0 0 0 20 0Z", "lemon") + p("M-16.5 0A16.5 16.5 0 0 0 16.5 0Z", "lemonFlesh") +
      s("M0 0V14M0 0L-10 11M0 0L10 11", "lemon", 1.6)) },
  tomato: { name: "Tomato", group: "vegetable",
    draw: () => [[-7, -4, 13], [9, 8, 11]].map(([x, y, r]) =>
      c(x, y, r, "tomato") + c(x, y, r - 3, "tomatoFlesh") + [0, 120, 240].map((a) => {
        const rad = (a * Math.PI) / 180, d = (r - 3) * 0.5;
        return e(x + Math.cos(rad) * d, y + Math.sin(rad) * d, r * 0.22, r * 0.14, "tomato", `transform="rotate(${a} ${n(x + Math.cos(rad) * d)} ${n(y + Math.sin(rad) * d)})"`);
      }).join("")).join("") },
  cucumber: { name: "Cucumber", group: "vegetable",
    draw: () => [[-11, -5], [6, -9], [-3, 9], [13, 6]].map(([x, y]) =>
      c(x, y, 8, "basil") + c(x, y, 6.6, "cabbage") + c(x - 1.5, y, 1, "cucumber") + c(x + 1.5, y + 1, 1, "cucumber") + c(x, y - 2, 1, "cucumber")).join("") },
  carrot: { name: "Carrot", group: "vegetable",
    draw: () => [[-14, -9, 18], [-14, -1, 12], [-12, 7, 6], [-6, 14, 2]].map(([x, y, r]) =>
      g(`rotate(${r})`, s(`M${x} ${y}H${x + 26}`, "carrot", 4.6))).join("") },
  bean_sprouts: { name: "Bean sprouts", group: "vegetable",
    draw: () => ["M-18 -8C-8 -14 4 -12 12 -6", "M-16 2C-6 -4 6 -2 16 4", "M-12 12C-2 6 8 10 18 12", "M-4 -16C2 -10 2 0 -2 8"]
      .map((d) => s(d, "chinaDeep", 5.2) + s(d, "sprout", 3)).join("") +
      [[12, -6], [16, 4], [18, 12], [-2, 8]].map(([x, y]) => c(x, y, 3, "lemonFlesh") + c(x, y, 3, "chinaDeep", 'fill-opacity="0" stroke="#CDBFAB" stroke-width="1"')).join("") },
  lettuce: { name: "Lettuce", group: "vegetable",
    draw: () => p("M-21 4C-24 -6 -14 -14 -6 -10C-2 -18 10 -18 12 -10C20 -12 25 -2 20 4C24 10 16 16 8 13C2 18 -10 18 -14 12C-20 14 -24 10 -21 4Z", "lettuce") +
      s("M-14 4C-6 -2 6 -2 16 2", "herb", 2.2) + s("M-4 -1L-8 -8M6 -1L4 -9M-2 3L-6 10M8 3L10 10", "herb", 1.6) },
  cabbage_slaw: { name: "Slaw", group: "vegetable",
    draw: () => [[-18, -8, 14, "cabbage"], [-14, 0, -10, "onionRed"], [-10, 8, 8, "cabbage"], [-2, -12, -6, "cabbage"], [2, -2, 16, "carrot"], [-4, 12, -14, "cabbage"], [6, 6, 4, "onionRed"], [10, -10, 10, "cabbage"], [8, 14, -8, "cabbage"]]
      .map(([x, y, r, col]) => s(`M${x} ${y}l14 ${r / 3}`, col, 3.4)).join("") },
  avocado: { name: "Avocado", group: "vegetable",
    draw: () => g(at(0, 1, -24), p("M0 -21C9 -21 12 -10 14 0C17 12 10 21 0 21C-10 21 -17 12 -14 0C-12 -10 -9 -21 0 -21Z", "avocadoSkin") +
      p("M0 -17.5C7 -17.5 9.5 -8 11 0C13.5 10 8 17.5 0 17.5C-8 17.5 -13.5 10 -11 0C-9.5 -8 -7 -17.5 0 -17.5Z", "avocado") +
      p("M0 -10C5 -10 7 -4 8 2C9 9 5 13 0 13C-5 13 -9 9 -8 2C-7 -4 -5 -10 0 -10Z", "avocadoPit") +
      c(0, 4, 7.5, "woodDeep") + c(-2.4, 1.6, 2.2, "wood", 'opacity=".8"')) },
  red_onion: { name: "Red onion", group: "vegetable",
    draw: () => [[-6, -2, 13, 9], [8, 6, 10, 7]].map(([x, y, rx, ry]) =>
      `<ellipse cx="${x}" cy="${y}" rx="${rx}" ry="${ry}" fill="none" stroke="${k("onionRed")}" stroke-width="3"/>` +
      `<ellipse cx="${x}" cy="${y}" rx="${rx - 4}" ry="${ry - 3.4}" fill="none" stroke="${k("onionRed")}" stroke-width="2"/>`).join("") },
  corn: { name: "Corn", group: "vegetable",
    draw: () => [[-12, -8], [-4, -10], [4, -8], [12, -10], [-14, 0], [-6, -1], [2, 1], [10, -1], [17, 2], [-10, 9], [-2, 9], [6, 10], [14, 10]]
      .map(([x, y]) => rr(x - 3.6, y - 3.6, 7.2, 7.2, 2.4, "corn") + c(x - 1, y - 1, 1.2, "lemonFlesh")).join("") },
  potato: { name: "Potato", group: "vegetable",
    draw: () => [[-10, -4, -12, 1], [9, -8, 20, 0.92], [3, 9, -4, 1.02]].map(([x, y, r, sc]) =>
      g(at(x, y, r, sc), p("M-12 3L-6 -7L8 -7L12 2L8 8H-8Z", "tofuFried", `stroke="${k("tofuFried")}" stroke-width="3" stroke-linejoin="round"`) +
        p("M-11 2L-6 -7L8 -7L4 2Z", "potato", `stroke="${k("potato")}" stroke-width="3" stroke-linejoin="round"`) +
        s("M-7 5.5H4", "breadCrust", 2.2, 'opacity=".5"') + s("M-4 -4H3", "cheeseWhite", 2.2, 'opacity=".7"'))).join("") },
  peppers: { name: "Peppers", group: "vegetable",
    draw: () => [[-8, -5, 1, "tomato", 0], [9, 7, 0.86, "herb", 25]].map(([x, y, sc, col, r]) =>
      g(at(x, y, r, sc), s("M0 -10C6 -15 14 -9 11 -2C14 5 8 13 0 9C-8 13 -14 5 -11 -2C-14 -9 -6 -15 0 -10Z", col, 5) +
        [[-3, -2], [3, -3], [0, 3]].map(([dx, dy]) => c(dx, dy, 1.5, "lemonFlesh")).join(""))).join("") },
  pickled_radish: { name: "Pickled radish", group: "vegetable",
    draw: () => [[-7, -9, -16], [8, 0, 10], [-5, 9, -8]].map(([x, y, r]) =>
      g(at(x, y, r), p("M-13 -4A13 13 0 0 0 13 -4Z", "yolk") + p("M-10.5 -4A10.5 10.5 0 0 0 10.5 -4Z", "pineapple") + s("M-5 -1.5H5", "lemonFlesh", 2.2, 'opacity=".7"'))).join("") },
  peas: { name: "Peas", group: "vegetable",
    draw: () => [[-12, -5], [-4, -10], [5, -6], [13, -9], [-14, 5], [-5, 3], [4, 5], [13, 2], [-8, 12], [2, 13], [11, 11]]
      .map(([x, y]) => c(x, y, 4.6, "pea") + c(x - 1.4, y - 1.4, 1.3, "limeFlesh")).join("") },
  cooked_greens: { name: "Cooked greens", group: "vegetable",
    draw: () => p("M-21 7C-24 -1 -17 -7 -13 -6C-12 -15 -1 -18 4 -12C12 -17 21 -9 17 -2C24 2 22 12 13 12C8 18 -3 17 -6 13C-13 17 -20 14 -21 7Z", "herb") +
      s("M-15 5C-11 -3 -3 -5 2 0S13 4 15 -1M-12 10C-6 5 2 7 9 8M-8 -8C-4 -11 1 -9 3 -7", "basil", 3) + s("M-9 0C-6 -3 -3 -3 -1 -2M8 -9C11 -10 13 -8 13 -6", "scallion", 2.5) },
  green_beans: { name: "Green beans", group: "vegetable",
    draw: () => [[-3, -11, -16], [3, -3, 8], [-3, 5, -10], [3, 13, 6]].map(([x, y, r]) =>
      g(at(x, y, r), s("M-17 2C-8 -4 8 -4 17 2", "herb", 5.6) + s("M-11 -1.5C-4 -4 4 -4 11 -1.5", "scallion", 1.8))).join("") },
  broccoli: { name: "Broccoli", group: "vegetable",
    draw: () => florets("M-4 2H4L3 15C2 17 -2 17 -3 15Z", "pickle", "herb", "scallion", [[-6, -8, 2.4], [4, -9, 2.2], [-9, -1, 1.8], [7, -1, 1.8]]) },
  cauliflower: { name: "Cauliflower", group: "vegetable",
    draw: () => florets("M-5 2H5L3 15C2 17 -2 17 -3 15Z", "cabbage", "cream", "riceShade", [[-6, -8, 2.2], [4, -9, 2], [0, 1, 2]], `stroke="${k("chinaDeep")}" stroke-width="1.6"`) },
  eggplant: { name: "Eggplant", group: "vegetable",
    draw: () => [[-9, -5, -10], [9, -2, 14], [-1, 10, 0]].map(([x, y, r]) =>
      g(at(x, y, r), e(0, 0, 12, 9.5, "ube") + e(0, -0.8, 9.2, 7, "onion") + [[-4, -2], [3, -3], [0, 2], [5, 1]].map(([dx, dy]) => e(dx, dy, 1.4, 1, "breadCrust")).join(""))).join("") },
  squash: { name: "Pumpkin or sweet potato", group: "vegetable",
    draw: () => [[-7, -8, -18], [8, -1, 12], [-5, 10, -6]].map(([x, y, r]) =>
      g(at(x, y, r), p("M-14 -4C-8 1 8 1 14 -4C13 5 7 9 0 9S-13 5 -14 -4Z", "breadCrust") + p("M-14 -4C-8 1 8 1 14 -4C12 3 7 6 0 6S-12 3 -14 -4Z", "carrot") + s("M-7 2.5C-3 3.6 3 3.6 7 2.5", "mango", 2.5))).join("") },
  mushroom: { name: "Mushroom", group: "vegetable",
    draw: () => [[-8, -2, -10, 1], [10, 6, 12, 0.85]].map(([x, y, r, sc]) =>
      g(at(x, y, r, sc), p("M-14 2C-14 -10 14 -10 14 2Z", "mushroom") + rr(-5, 1, 10, 12, 3, "onion") + s("M-10 2H10", "woodDeep", 1.6, 'opacity=".6"'))).join("") },
  kimchi: { name: "Kimchi", group: "vegetable",
    draw: () => [[-8, -4, -14], [8, -6, 18], [0, 9, -4]].map(([x, y, r]) =>
      g(at(x, y, r), p("M-11 -6C-4 -10 6 -9 11 -5C13 0 10 6 4 7C-2 9 -9 7 -12 2C-13 -1 -13 -4 -11 -6Z", "kimchi") + s("M-7 -2C-2 -4 3 -3 7 -1", "cabbage", 2, 'opacity=".8"'))).join("") },
  nori: { name: "Nori", group: "garnish",
    draw: () => g(at(0, 0, -8), rr(-9, -18, 18, 36, 2, "seaweed") + s("M-5 -12V12M0 -14V14M5 -12V12", "basil", 1.2, 'opacity=".5"')) },
  sesame: { name: "Sesame", group: "garnish",
    draw: () => [[-14, -8, 20, "sesame"], [-4, -12, -30, "sesameBlack"], [8, -10, 60, "sesame"], [15, -2, 0, "sesame"], [-16, 2, -60, "sesame"], [-6, 0, 40, "sesame"], [4, 2, -10, "sesameBlack"], [13, 8, 30, "sesame"], [-10, 11, 70, "sesame"], [0, 13, -40, "sesame"], [9, 15, 10, "sesameBlack"], [-2, -4, 80, "sesame"]]
      .map(([x, y, r, col]) => e(x, y, 2.6, 1.6, col, `transform="rotate(${r} ${x} ${y})"` + (col === "sesame" ? ` stroke="${k("breadCrust")}" stroke-width=".6"` : ""))).join("") },
  peanuts: { name: "Peanuts", group: "garnish",
    draw: () => [[-12, -6, 0], [-2, -10, 40], [9, -6, 80], [15, 4, 10], [-14, 6, 60], [-4, 4, 120], [6, 8, 20], [-6, 14, 70], [4, 15, 150]]
      .map(([x, y, r]) => p("M-4 -3L3 -4L5 2L0 5L-5 2Z", "peanut", `transform="translate(${x} ${y}) rotate(${r})"`)).join("") },
  tree_nuts: { name: "Nuts", group: "garnish",
    draw: () => [[-11, -7, 30], [6, -11, -40], [14, 3, 65], [-3, 4, -15], [-14, 10, 80], [6, 14, 20]].map(([x, y, r]) =>
      g(at(x, y, r), p("M0 -8.5C5 -5 6 1 4 5C2 8 -2 8 -4 5C-6 1 -5 -5 0 -8.5Z", "peanut") + s("M-1 -3C-2 0 -2 2 -1 4", "porkFat", 1.8))).join("") },
  olives: { name: "Olives", group: "vegetable",
    draw: () => [[-10, -4], [8, -8], [2, 9], [-12, 11], [15, 5]].map(([x, y]) => e(x, y, 6.5, 5.4, "olive") + e(x, y, 2.4, 2, "pickle")).join("") },
  fries: { name: "Fries", group: "side",
    draw: () => [[-15, -16, 16], [-6, -19, 6], [3, -18, -4], [12, -16, -14]]
      .map(([x, y, r]) => g(`rotate(${r} ${x} 0)`, rr(x - 3.4, y, 6.8, 34, 1.8, "potato") + rr(x + 1, y, 2.4, 34, 1.2, "breadCrust", 'opacity=".45"') + rr(x - 3.4, y, 6.8, 5, 1.8, "breadCrust", 'opacity=".6"'))).join("") },
  chips: { name: "Tortilla chips", group: "side",
    draw: () => [[-9, -6, -14], [10, -5, 20], [0, 9, 172]].map(([x, y, r]) =>
      g(at(x, y, r), p("M0 -10L11 8Q0 11 -11 8Z", "curry", `stroke="${k("curry")}" stroke-width="3" stroke-linejoin="round"`) +
        p("M0 -10L10 6Q0 9 -10 6Z", "noodle", `stroke="${k("noodle")}" stroke-width="2" stroke-linejoin="round"`) + c(-3, 2, 1.4, "breadCrust") + c(3, 4, 1.4, "breadCrust") + c(1, -4, 1.3, "breadCrust"))).join("") },
  plantain: { name: "Plantain", group: "side",
    draw: () => [[-9, -6, -20], [8, -7, 15], [0, 9, -5]].map(([x, y, r]) =>
      g(at(x, y, r), e(0, 0, 11, 7.5, "breadCrust") + e(0, -0.5, 9, 5.8, "plantain") + e(-3, -2.5, 3.4, 1.6, "lemonFlesh", 'opacity=".7"'))).join("") },
  mango: { name: "Mango", group: "fruit",
    draw: () => [[-10, -7], [6, -9], [-4, 7], [12, 6], [-15, 9]].map(([x, y], i) => cube(x, y, 11.5, "mango", "curry", i * 9 - 10)).join("") },
  banana: { name: "Banana", group: "fruit",
    draw: () => [[-10, -5, -10], [8, -8, 12], [-2, 8, 4], [14, 8, -14]].map(([x, y, r]) =>
      g(at(x, y, r), e(0, 0, 9.4, 8.2, "corn") + e(0, -0.4, 7.4, 6.2, "lemonFlesh") + c(-2, -1, 1.3, "breadCrust") + c(2, -1, 1.3, "breadCrust") + c(0, 2, 1.3, "breadCrust"))).join("") },
  citrus: { name: "Orange", group: "fruit",
    draw: () => g(at(0, 0, 12), c(0, 0, 18, "carrot") + c(0, 0, 15, "lemonFlesh") +
      [0, 60, 120, 180, 240, 300].map((a) => p("M0 -2.4L5.4 -11.4A13 13 0 0 0 -5.4 -11.4Z", "mango", `transform="rotate(${a})"`)).join("")) },
  berries: { name: "Berries", group: "fruit",
    draw: () => [[-9, 2, 8.5], [8, 4, 8], [-1, -10, 7.5]].map(([x, y, r]) => c(x, y, r, "berry") + c(x - r / 3, y - r / 3, r / 4, "cream", 'opacity=".6"')).join("") +
      leaf(5, -13, -30, 0.55, "mint", false) },

  // ---- dairy, sauces, sweet
  cheese_shreds: { name: "Cheese", group: "dairy",
    draw: () => [[-18, -8, 10], [-10, 0, -14], [-14, 10, 4], [-2, -12, 18], [2, 4, -6], [-4, 14, 12], [8, -6, -18], [10, 10, 8], [14, 0, 20]]
      .map(([x, y, r]) => s(`M${x} ${y}l10 ${n(r / 4)}`, "cheese", 3.6)).join("") },
  melted_cheese: { name: "Melted cheese", group: "dairy",
    draw: () => p("M-20 -8C-20 -14 20 -14 20 -8V2C20 6 16 6 15 2V6C15 12 9 12 9 6V2C9 0 6 0 5 3V12C5 18 -2 18 -2 12V0C-2 -2 -6 -2 -7 2V5C-7 10 -14 10 -14 5V0C-16 2 -20 0 -20 -4Z", "cheese") +
      s("M-14 -8H14", "lemonFlesh", 2, 'opacity=".7"') },
  feta: { name: "Feta", group: "dairy",
    draw: () => [[-10, -6], [7, -8], [-4, 8], [13, 6]].map(([x, y], i) =>
      g(at(x, y, i * 11 - 8), rr(-6, -6, 12, 12, 2.2, "cheeseWhite", `stroke="${k("chinaDeep")}" stroke-width="1.4"`) + c(-2, -1, 0.9, "chinaDeep") + c(2, 2, 0.9, "chinaDeep"))).join("") },
  sour_cream: { name: "Sour cream", group: "sauce", draw: () => dollop("sauceWhite", "chinaDeep", "chinaDeep") },
  salsa: { name: "Salsa", group: "sauce",
    draw: () => dollop("sauceRed", null, null) + c(-8, 2, 3, "tomato") + c(4, -5, 2.6, "tomato") + c(9, 6, 2, "onion") + c(-2, 8, 2, "onion") + c(-3, -2, 1.8, "herb") + c(12, -1, 1.6, "herb") },
  white_drizzle: { name: "White sauce", group: "sauce", draw: () => drizzle("sauceWhite", "chinaDeep") },
  red_drizzle: { name: "Hot sauce", group: "sauce", draw: () => drizzle("sauceRed", null) },
  brown_drizzle: { name: "Brown sauce", group: "sauce", draw: () => drizzle("sauceBrown", null) },
  gravy: { name: "Gravy", group: "sauce", draw: () => pool("gravy", "bread") },
  spread: { name: "Spread", group: "sauce",
    draw: () => pool("chickpea", "tofu") + s("M-9 2C-7 -6 7 -7 9 0C10 6 -2 7 -3 2C-3 -1 3 -1 4 1", "breadCrust", 2.2, 'opacity=".55"') },
  chocolate: { name: "Chocolate", group: "sweet", draw: () => drizzle("chocolate", null) },
  whipped_cream: { name: "Whipped cream", group: "sweet",
    draw: () => p("M-18 14C-22 6 -14 2 -10 2C-14 -6 -6 -12 0 -10C2 -18 10 -16 8 -8C16 -8 18 0 12 4C20 6 18 14 12 14Z", "cream", `stroke="${k("chinaDeep")}" stroke-width="1.6"`) +
      s("M-10 8C-4 4 4 4 10 8M-4 -2C0 -5 4 -4 6 -1", "chinaDeep", 1.6) },
  ice_cream: { name: "Ice cream", group: "sweet",
    draw: () => p("M-16 2C-20 -14 -6 -20 0 -20C8 -20 20 -14 16 2C18 4 14 8 12 6C10 12 4 12 4 6C0 10 -6 10 -6 5C-10 8 -16 6 -16 2Z", "cream", `stroke="${k("chinaDeep")}" stroke-width="1.6"`) +
      e(-5, -11, 4, 2.4, "eggWhite", 'transform="rotate(-25 -5 -11)"') },
  boba: { name: "Boba", group: "sweet",
    draw: () => [[-14, 4], [-6, 0], [2, 3], [10, -1], [17, 4], [-10, 11], [-2, 10], [6, 11], [14, 12], [-17, 14], [0, -6], [-9, -7], [9, -8]]
      .map(([x, y]) => c(x, y, 4.6, "boba") + c(x - 1.5, y - 1.5, 1.3, "milkTea", 'opacity=".9"')).join("") },
};

// Dark toppings get a thin light rim so they separate from dark fills (brown
// soup, coffee, red sauce, ube) and from the dark-mode placemats. The rim is a
// copy of the topping drawn underneath in one light ink, every shape widened by
// RIM_W units on each side. Inks stay the same in light and dark mode; on light
// fills the rim disappears and the dark body does the work. Which toppings get
// it is a rule, checked by glyphs/edge-check.mjs: a topping whose outline fails
// 3:1 on the darkest dark-mode placemat gets the rim, and every rimmed topping
// must then pass 3:1 on every dark fill.
const RIM_INK = "chinaShade";
const RIM_W = 1.2;
const RIMMED = ["beans", "nori", "chocolate", "boba", "brown_drizzle", "beef_chunks", "ground_beef", "dried_chili",
  "meatballs", "olives", "lamb_chunks", "beef_slices", "red_onion", "red_drizzle", "gravy", "basil", "tuna", "berries", "salsa",
  "chili_slices", "sausage", "avocado", "bacon", "chashu", "eggplant"];
const rimOf = (markup) => markup.replace(/<(circle|ellipse|path|rect)(\s[^>]*?)\/>/g, (_, tag, a) => {
  a = a.replace(/\s(?:opacity|fill-opacity)="[^"]*"/g, "");
  const stroked = /fill="none"/.test(a);
  const w = /stroke-width="([\d.]+)"/.exec(a);
  if (!stroked) a = a.replace(/fill="#[0-9A-Fa-f]{6}"/, `fill="${k(RIM_INK)}"`);
  a = a.replace(/\sstroke(?:-width|-linejoin|-linecap)?="[^"]*"/g, "");
  const width = n((w ? +w[1] : 0) + 2 * RIM_W);
  return `<${tag}${a} stroke="${k(RIM_INK)}" stroke-width="${width}" stroke-linejoin="round" stroke-linecap="round"/>`;
});
for (const id of RIMMED) {
  const t = TOPPINGS[id];
  if (!t) throw new Error(`RIMMED names unknown topping ${id}`);
  const draw = t.draw;
  t.draw = () => { const m = draw(); return rimOf(m) + m; };
  t.rim = true;
}

// ------------------------------------------------------------------ vessels
// Drawn on the 200 x 200 grid; the placemat is a circle of radius 96 at (100,100).
// back(fill) draws under the toppings, front(fill) over them. Each slot places
// the topping box: centre x, y in grid units, scale (1 = 48 units wide) and
// rotation in degrees. Slot i takes topping i; the README says what goes first.

const plate = () => shadow(100, 152, 74, 14) + e(100, 146, 74, 19, "chinaShade") + e(100, 141, 74, 18, "china") + e(100, 141, 56, 12, "chinaShade", 'opacity=".55"');
const smallPlate = () => shadow(100, 150, 60, 11) + e(100, 145, 60, 15, "chinaShade") + e(100, 141, 60, 14, "china") + e(100, 141, 45, 9.5, "chinaShade", 'opacity=".55"');
const bowlBack = () => shadow(100, 170, 46, 8) + p("M78 160h44l-3 10H81z", "chinaShade") +
  p("M30 104c0 36 31 62 70 62s70-26 70-62z", "china") + p("M146 104c0 30-18 54-46 62 39 0 70-26 70-62z", "chinaShade", 'opacity=".7"') +
  e(100, 104, 70, 15, "chinaDeep");
const bowlLip = () => s("M30 104a70 15 0 0 0 140 0", "china", 5) + s("M30 104a70 15 0 0 1 140 0", "china", 3.4);
const grains = (cx, w, top, base) =>
  [[-0.5, 0.45], [-0.15, 0.25], [0.2, 0.5], [0.45, 0.7], [-0.3, 0.75], [0.05, 0.8]]
    .map(([fx, fy]) => s(`M${n(cx + fx * w)} ${n(top + fy * (base - top))}l5 -2`, "riceShade", 2.4)).join("");
const riceDome = (x0, x1, top, base, col) => {
  const m = (x0 + x1) / 2, w = (x1 - x0) / 2, kk = top + (base - top) * 0.22;
  return p(`M${x0} ${base}C${x0} ${n(kk)} ${n(m - w * 0.55)} ${top} ${m} ${top}C${n(m + w * 0.55)} ${top} ${x1} ${n(kk)} ${x1} ${base}Z`, col) + grains(m, w, top, base);
};
const RICE = { white: "rice", fried: "riceFried", yellow: "riceYellow" };
const riceFlecks = (fill, pts) => (fill === "fried" ? pts.map(([x, y], i) => c(x, y, 2.4, i % 2 ? "pea" : "carrot")).join("") : "");
const BROTH = {
  clear: ["brothClear", "riceNoodle"], rich: ["broth", "noodle"], red: ["brothRed", "noodle"],
  creamy: ["brothCreamy", "noodle"], curry: ["curry", "noodle"], green: ["brothGreen", "riceNoodle"], brown: ["gravy", "noodle"],
};
const noodlesOn = (y, col) => [0, 1, 2].map((i) => s(`M${52 + i * 6} ${y + i * 4}c12-7 20 7 32 0s20 7 32 0 16 6 24 2`, col, 4.2)).join("");

const VESSELS = {
  rice_plate: {
    name: "Rice plate", fills: ["white", "fried", "yellow"],
    back: (f) => plate() + riceDome(42, 118, 92, 140, RICE[f]) + riceFlecks(f, [[60, 122], [80, 104], [96, 126], [70, 112]]),
    slots: [{ x: 128, y: 124, scale: 1.05, rotation: 0, role: "main" }, { x: 96, y: 104, scale: 0.95, rotation: 0, role: "top" }, { x: 58, y: 118, scale: 0.75, rotation: -20, role: "garnish" }],
  },
  plate: {
    name: "Plate", fills: ["plain"],
    back: () => plate(),
    slots: [{ x: 104, y: 126, scale: 1.25, rotation: 0, role: "main" }, { x: 70, y: 132, scale: 0.9, rotation: -10, role: "side" }, { x: 138, y: 130, scale: 0.8, rotation: 10, role: "garnish" }],
  },
  rice_bowl: {
    name: "Rice bowl", fills: ["white"],
    back: () => bowlBack() + p("M36 104C38 80 70 74 100 74C130 74 162 80 164 104Z", RICE.white) + grains(100, 56, 78, 104),
    front: () => bowlLip(),
    slots: [{ x: 112, y: 88, scale: 1.05, rotation: 0, role: "main" }, { x: 76, y: 92, scale: 0.9, rotation: -8, role: "side" }, { x: 140, y: 96, scale: 0.72, rotation: 12, role: "garnish" }],
  },
  bowl: {
    name: "Bowl", fills: ["plain"],
    back: () => bowlBack() + e(100, 106, 58, 10, "chinaShade"),
    front: () => bowlLip(),
    slots: [{ x: 106, y: 92, scale: 1.15, rotation: 0, role: "main" }, { x: 70, y: 97, scale: 0.92, rotation: -10, role: "side" }, { x: 140, y: 97, scale: 0.8, rotation: 10, role: "garnish" }],
  },
  noodle_soup_bowl: {
    name: "Noodle soup", fills: ["rich", "clear", "red", "creamy", "curry"],
    back: (f) => bowlBack() + e(100, 104, 66, 13, BROTH[f][0]) + noodlesOn(97, BROTH[f][1]),
    front: () => bowlLip(),
    slots: [{ x: 110, y: 96, scale: 1, rotation: 0, role: "main" }, { x: 76, y: 100, scale: 0.85, rotation: -10, role: "side" }, { x: 140, y: 101, scale: 0.72, rotation: 10, role: "garnish" }],
  },
  soup_bowl: {
    name: "Soup", fills: ["clear", "red", "creamy", "curry", "green", "brown"],
    back: (f) => bowlBack() + e(100, 104, 66, 13, BROTH[f][0]) + e(84, 101, 18, 3.5, "cream", 'opacity=".28"'),
    front: () => bowlLip(),
    slots: [{ x: 108, y: 97, scale: 1, rotation: 0, role: "main" }, { x: 74, y: 101, scale: 0.85, rotation: -10, role: "side" }, { x: 140, y: 101, scale: 0.72, rotation: 10, role: "garnish" }],
  },
  noodle_plate: {
    name: "Noodles", fills: ["wheat", "rice", "pasta", "red", "brown"],
    back: (f) => {
      const base = { wheat: "noodle", rice: "riceNoodle", pasta: "pasta", red: "pasta", brown: "tofuFried" }[f];
      const strand = { wheat: "breadCrust", rice: "riceShade", pasta: "breadCrust", red: "breadCrust", brown: "sauceBrown" }[f];
      const loops = ["M58 132C62 112 88 108 100 116S136 112 142 128", "M64 124C76 106 96 112 104 104S132 104 138 118", "M70 136C82 118 108 126 118 112", "M86 116C96 98 118 100 128 110"]
        .map((d) => s(d, strand, 3, 'opacity=".55"')).join("");
      return plate() + e(100, 126, 50, 18, base) + p("M52 128C56 102 84 94 100 94S146 104 148 128Z", base) + loops +
        (f === "red" ? p(blob(18, 6, 0.15), "sauceRed", 'transform="translate(100 108) scale(1 .6)"') : "");
    },
    slots: [{ x: 104, y: 106, scale: 0.95, rotation: 0, role: "main" }, { x: 74, y: 118, scale: 0.8, rotation: -10, role: "side" }, { x: 134, y: 116, scale: 0.75, rotation: 10, role: "garnish" }],
  },
  wrap: {
    name: "Wrap", fills: ["flour"],
    back: () => shadow(100, 168, 30, 6) + p("M66 84L82 162C84 168 116 168 118 162L134 84Z", "flatbread") + e(100, 84, 34, 10, "gravy"),
    front: () => s("M66 84A34 10 0 0 0 134 84", "flatbread", 5) +
      p("M71 112C88 118 112 118 129 112L118 162C116 168 84 168 82 162Z", "paper", `stroke="${k("chinaDeep")}" stroke-width="1.6"`) +
      s("M76 124C92 130 108 130 126 124", "chinaDeep", 1.4),
    slots: [{ x: 100, y: 78, scale: 0.95, rotation: 0, role: "main" }, { x: 80, y: 82, scale: 0.8, rotation: -15, role: "side" }, { x: 121, y: 80, scale: 0.75, rotation: 15, role: "garnish" }],
  },
  taco: {
    name: "Tacos", fills: ["corn", "flour"],
    // Two narrow shells, tilted apart: a pair of tacos never reads as a bowl.
    back: (f) => shadow(100, 156, 64, 7) + [[70, -9], [130, 9]].map(([cx, r]) => g(`rotate(${r} ${cx} 120)`,
      p(`M${cx - 34} 92A34 32 0 0 0 ${cx + 34} 92Z`, f === "corn" ? "breadCrust" : "tortilla"))).join(""),
    front: (f) => [[70, -9], [130, 9]].map(([cx, r]) => g(`rotate(${r} ${cx} 120)`,
      p(`M${cx - 36} 100A36 40 0 0 0 ${cx + 36} 100Q${cx} 110 ${cx - 36} 100Z`, f === "corn" ? "tortilla" : "flatbread", `stroke="${k("breadCrust")}" stroke-width="2"`) +
      s(`M${cx - 32} 104Q${cx} 113 ${cx + 32} 104`, "breadCrust", 2.2, 'opacity=".5"') +
      [[-16, 18], [4, 30], [18, 16], [-4, 12]].map(([dx, dy]) => c(cx + dx, 100 + dy, 2.6, "breadCrust", 'opacity=".55"')).join(""))).join(""),
    slots: [{ x: 70, y: 88, scale: 0.95, rotation: -9, role: "main" }, { x: 130, y: 88, scale: 0.95, rotation: 9, role: "side" }, { x: 100, y: 96, scale: 0.6, rotation: 0, role: "garnish" }],
  },
  sandwich: {
    name: "Sandwich", fills: ["roll"],
    back: () => shadow(100, 150, 70, 8) + p("M34 126Q34 146 56 148H144Q166 146 166 126Z", "bread") + s("M40 134Q44 144 58 145H142", "breadCrust", 2.4, 'opacity=".5"'),
    front: () => p("M30 118Q36 82 100 82Q164 82 170 118Q170 124 160 124H40Q30 124 30 118Z", "bread") +
      s("M62 96L74 106M92 92L104 102M122 94L134 104", "breadCrust", 3) + s("M36 116Q40 90 100 88", "flatbread", 3, 'opacity=".6"'),
    slots: [{ x: 100, y: 130, scale: 0.85, rotation: 0, role: "main" }, { x: 64, y: 130, scale: 0.8, rotation: 0, role: "side" }, { x: 136, y: 130, scale: 0.75, rotation: 0, role: "garnish" }],
  },
  burger: {
    name: "Burger", fills: ["sesame", "plant"],
    back: (f) => shadow(100, 160, 62, 8) + p("M44 136Q44 156 64 156H136Q156 156 156 136Z", "bread") +
      (f === "plant"
        ? rr(40, 118, 120, 20, 10, "gravy") + [[54, 131], [74, 129], [92, 133], [112, 129], [130, 133], [146, 130]].map(([x, y], i) => c(x, y, 2.8, i % 2 ? "carrot" : "pea")).join("")
        : rr(40, 118, 120, 20, 10, "beef") + s("M46 130H154", "sauceBrown", 3, 'opacity=".6"')) + s(wave(38, 162, 118, 4, 8), "lettuce", 6),
    front: () => p("M40 110Q40 66 100 66Q160 66 160 110Q160 114 154 114H46Q40 114 40 110Z", "bread") +
      s("M50 100Q54 76 100 74", "flatbread", 3, 'opacity=".6"') +
      [[70, 84, 20], [92, 78, -10], [114, 82, 30], [132, 92, -20], [84, 96, 50], [108, 98, -40]].map(([x, y, r]) => e(x, y, 3, 1.8, "sesame", `transform="rotate(${r} ${x} ${y})"`)).join(""),
    slots: [{ x: 100, y: 116, scale: 1.2, rotation: 0, role: "main" }, { x: 72, y: 118, scale: 0.9, rotation: -6, role: "side" }, { x: 128, y: 118, scale: 0.9, rotation: 6, role: "garnish" }],
  },
  slice: {
    name: "Slice", fills: ["red", "plain"],
    back: (f) => shadow(100, 168, 30, 6) + p("M46 78L154 78L100 168Z", "breadCrust") + p("M52 84L148 84L100 160Z", "sauceRed") +
      (f === "red" ? p("M58 88L142 88L100 152Z", "cheese") : "") + rr(40, 68, 120, 18, 9, "bread") + s("M48 74H152", "breadCrust", 2.4, 'opacity=".5"'),
    slots: [{ x: 100, y: 106, scale: 0.9, rotation: 0, role: "main" }, { x: 80, y: 96, scale: 0.7, rotation: -10, role: "side" }, { x: 112, y: 132, scale: 0.65, rotation: 8, role: "garnish" }],
  },
  roll: {
    name: "Roll", fills: ["nori"],
    back: () => plate() + [[62, 116], [138, 116], [100, 124]].map(([x, y]) =>
      p(`M${x - 21} ${y - 10}V${y + 12}A21 10 0 0 0 ${x + 21} ${y + 12}V${y - 10}Z`, "seaweed", `stroke="${k("chinaShade")}" stroke-width="2.4"`) +
      s(`M${x - 12} ${y + 5}V${y + 14}M${x - 1} ${y + 7}V${y + 16}`, "basil", 1.6, 'opacity=".6"') +
      e(x, y - 10, 21, 10, "seaweed", `stroke="${k("chinaShade")}" stroke-width="1.4"`) + e(x, y - 10, 18, 8, "rice")).join(""),
    slots: [{ x: 100, y: 111, scale: 0.68, rotation: 0, role: "main" }, { x: 62, y: 103, scale: 0.6, rotation: -8, role: "side" }, { x: 138, y: 103, scale: 0.6, rotation: 8, role: "garnish" }],
  },
  board: {
    name: "Board", fills: ["wood"],
    back: () => shadow(100, 156, 76, 10) + rr(150, 118, 34, 14, 7, "woodDeep") +
      p("M40 114Q40 104 52 104H148Q160 104 160 114L166 142Q166 152 154 152H46Q34 152 34 142Z", "wood") +
      s("M48 118H150M44 132H156M46 144H120", "woodDeep", 1.6, 'opacity=".4"') + c(176, 125, 3, "wood"),
    slots: [{ x: 100, y: 122, scale: 0.9, rotation: 0, role: "main" }, { x: 62, y: 126, scale: 0.8, rotation: 0, role: "side" }, { x: 138, y: 126, scale: 0.8, rotation: 0, role: "garnish" }],
  },
  skewer: {
    name: "Skewers", fills: ["plain"],
    back: () => plate() + s("M40 150L170 82", "wood", 3.6) + s("M36 152L46 147", "woodDeep", 6),
    slots: [{ x: 74, y: 132, scale: 0.75, rotation: -28, role: "main" }, { x: 104, y: 116, scale: 0.75, rotation: -28, role: "side" }, { x: 134, y: 100, scale: 0.75, rotation: -28, role: "garnish" }],
  },
  steamer: {
    name: "Steamer", fills: ["dumpling", "bao"],
    back: (f) => shadow(100, 152, 70, 10) + p("M34 106V138A66 18 0 0 0 166 138V106Z", "wood") + s("M34 122A66 18 0 0 0 166 122", "woodDeep", 2.6, 'opacity=".6"') +
      e(100, 106, 66, 18, "woodDeep") + e(100, 106, 60, 14, "wood") +
      [[74, 104], [126, 104], [100, 98]].map(([x, y]) => f === "bao"
        ? e(x, y - 2, 17, 13, "cream", `stroke="${k("chinaDeep")}" stroke-width="1.4"`) + e(x - 4, y - 7, 5, 2.4, "eggWhite")
        : p(`M${x - 18} ${y + 6}C${x - 18} ${y - 14} ${x + 18} ${y - 14} ${x + 18} ${y + 6}Z`, "cream", `stroke="${k("chinaDeep")}" stroke-width="1.4"`) +
          s(`M${x - 8} ${y - 6}L${x - 4} ${y + 4}M${x} ${y - 8}V${y + 4}M${x + 8} ${y - 6}L${x + 4} ${y + 4}`, "chinaDeep", 1.6)).join(""),
    front: () => s("M34 106A66 18 0 0 0 166 106", "wood", 5),
    slots: [{ x: 100, y: 90, scale: 0.6, rotation: 0, role: "main" }, { x: 74, y: 96, scale: 0.55, rotation: 0, role: "side" }, { x: 126, y: 96, scale: 0.55, rotation: 0, role: "garnish" }],
  },
  salad_bowl: {
    name: "Salad", fills: ["greens"],
    back: () => shadow(100, 150, 60, 9) + p("M26 108C30 152 170 152 174 108Z", "china") + p("M140 108C138 134 120 146 100 148C140 146 170 134 174 108Z", "chinaShade", 'opacity=".7"') +
      e(100, 108, 74, 14, "chinaDeep") +
      p("M32 108C28 96 42 88 52 92C56 80 72 80 78 88C86 78 102 78 108 88C116 78 134 80 138 90C150 86 168 94 166 108Z", "lettuce") +
      s("M46 102C52 94 60 94 66 100M86 96C92 88 102 88 108 96M124 98C130 92 140 92 146 100", "herb", 3),
    front: () => s("M26 108a74 14 0 0 0 148 0", "china", 5),
    slots: [{ x: 104, y: 94, scale: 0.95, rotation: 0, role: "main" }, { x: 70, y: 98, scale: 0.85, rotation: -10, role: "side" }, { x: 140, y: 98, scale: 0.78, rotation: 10, role: "garnish" }],
  },
  flatbread: {
    name: "Flatbread", fills: ["injera", "naan", "pupusa", "toast", "pancake"],
    back: (f) => {
      if (f === "injera") {
        return shadow(100, 146, 82, 14) + e(100, 132, 82, 22, "woodDeep", 'opacity=".25"') + e(100, 128, 82, 22, "injera") +
          [[60, 124], [78, 136], [104, 140], [130, 134], [146, 126], [88, 120], [120, 120], [70, 132], [138, 138]].map(([x, y]) => c(x, y, 1.8, "woodDeep", 'opacity=".35"')).join("");
      }
      if (f === "naan") {
        return plate() + p("M44 134C44 116 76 112 104 114C136 116 160 124 156 136C152 148 124 150 100 150C70 150 44 148 44 134Z", "flatbread") +
          [[66, 128, 6], [92, 122, 5], [120, 128, 7], [140, 136, 4], [84, 140, 5]].map(([x, y, r]) => e(x, y, r, r * 0.55, "breadCrust", 'opacity=".55"')).join("");
      }
      if (f === "toast") {
        return plate() + [[74, 132, -7], [126, 126, 6]].map(([x, y, r]) => g(at(x, y, r),
          p("M-31 14C-35 4 -36 -6 -29 -10C-27 -19 27 -19 29 -10C36 -6 35 4 31 14V19Q0 24 -31 19Z", "breadCrust") +
          p("M-27 13C-30 4 -31 -4 -25 -7C-23 -15 23 -15 25 -7C31 -4 30 4 27 13Q0 17 -27 13Z", "noodle") +
          [[-14, -4], [6, -8], [16, 5], [-4, 7]].map(([dx, dy]) => e(dx, dy, 3.4, 1.8, "bread")).join(""))).join("");
      }
      if (f === "pancake") {
        return plate() + [140, 131, 122].map((y) => e(100, y, 54, 15, "breadCrust") + e(100, y - 3, 54, 15, "noodle")).join("") +
          e(100, 119, 47, 12, "bread") + e(82, 115, 12, 3, "noodle", 'opacity=".6"');
      }
      return plate() + e(100, 132, 50, 16, "breadCrust") + e(100, 128, 50, 16, "bread") +
        [[80, 124, 5], [104, 132, 6], [122, 122, 4], [92, 136, 3]].map(([x, y, r]) => e(x, y, r, r * 0.55, "breadCrust", 'opacity=".7"')).join("");
    },
    slots: [{ x: 100, y: 120, scale: 0.85, rotation: 0, role: "main" }, { x: 66, y: 126, scale: 0.75, rotation: 0, role: "side" }, { x: 134, y: 126, scale: 0.75, rotation: 0, role: "garnish" }],
  },
  pastry: {
    name: "Pastry", fills: ["empanada", "flan", "round", "pie", "cookie", "pudding", "churro", "cannoli", "truffle"],
    back: (f) => {
      if (f === "empanada") {
        return smallPlate() + p("M50 132C50 96 150 96 150 132Z", "breadCrust") + p("M54 130C56 102 144 102 146 130Z", "bread") +
          [56, 68, 80, 92, 104, 116, 128, 140].map((x) => e(x, 131, 5, 4, "breadCrust")).join("") + s("M70 112C84 106 112 106 128 112", "flatbread", 3, 'opacity=".6"');
      }
      if (f === "round") {
        return smallPlate() + p("M54 134C50 104 74 92 100 92S150 104 146 134C146 142 54 142 54 134Z", "breadCrust") +
          p("M57 130C55 104 76 95 100 95S145 104 143 130C132 137 68 137 57 130Z", "bread") + s("M68 112C76 103 88 101 98 101", "flatbread", 4, 'opacity=".7"') +
          s("M84 118C94 113 108 113 118 118", "breadCrust", 3, 'opacity=".55"');
      }
      if (f === "pie") {
        return smallPlate() + p("M46 118L142 118V140L52 136Z", "riceYellow") + p("M46 126L142 128V136L49 132Z", "curry") + p("M50 134L142 136V143L54 139Z", "breadCrust") +
          p("M46 118L124 94Q142 98 148 118Z", "bread") + s("M70 114L122 98M92 114L132 102", "breadCrust", 2.6, 'opacity=".55"') +
          p("M124 94Q134 90 142 98Q152 108 152 120V140Q152 145 145 145Q139 145 139 139V118Q138 104 124 94Z", "breadCrust");
      }
      if (f === "cookie") {
        return smallPlate() + [[88, 134, 34], [114, 122, 32]].map(([x, y, r]) =>
          e(x, y + 5, r, r * 0.36, "breadCrust") + e(x, y, r, r * 0.36, "potato") +
          [[-0.5, -0.05], [-0.1, 0.16], [0.35, 0.06], [0.05, -0.18], [0.6, -0.08]].map(([dx, dy]) => e(x + dx * r, y + dy * r, 3, 1.7, "breadCrust", 'opacity=".6"')).join("")).join("");
      }
      if (f === "churro") {
        return smallPlate() + [[96, 136, -8], [104, 122, 7], [98, 108, -14]].map(([x, y, r]) => g(at(x, y, r),
          s("M-42 0H42", "breadCrust", 15) + s("M-42 -1H42", "bread", 11) + s("M-42 -3H42M-42 2.5H42", "breadCrust", 1.8) +
          [[-32, -5], [-14, 0], [4, -5], [20, 0], [36, -4]].map(([dx, dy]) => c(dx, dy, 1.6, "sugar")).join(""))).join("");
      }
      if (f === "cannoli") {
        return smallPlate() + [[104, 108, -12], [96, 130, 5]].map(([x, y, r]) => g(at(x, y, r),
          [-40, 40].map((dx) => c(dx, 0, 11, "cream", `stroke="${k("chinaDeep")}" stroke-width="1.6"`)).join("") +
          p("M-40 -13C-34 -9 34 -9 40 -13C44 -6 44 6 40 13C34 10 -34 10 -40 13C-44 6 -44 -6 -40 -13Z", "breadCrust") +
          p("M-38 -10C-32 -7 32 -7 38 -10C41 -5 41 1 39 5C30 3 -30 3 -39 5C-41 1 -41 -5 -38 -10Z", "bread") +
          s("M-6 -8C2 -4 4 4 0 11", "breadCrust", 2.6) + [[-24, -2], [-16, 5], [18, -3], [26, 4]].map(([dx, dy]) => c(dx, dy, 2, "breadCrust")).join(""))).join("");
      }
      if (f === "truffle") {
        return smallPlate() + [[70, 128], [130, 128], [100, 106], [100, 134]].map(([x, y]) =>
          c(x, y, 17, "chocolate", `stroke="${k("chinaShade")}" stroke-width="2"`) +
          [[-7, -8, 30], [3, -10, -20], [-10, 2, 70], [0, 0, 10], [9, -3, 80], [5, 8, -40], [-5, 10, 20]].map(([dx, dy, r]) => g(at(x + dx, y + dy, r), s("M-2.4 0H2.4", "gravy", 2.6))).join("")).join("");
      }
      if (f === "pudding") {
        return smallPlate() + p("M62 138C66 112 72 100 82 97Q100 91 118 97C128 100 134 112 138 138Q100 147 62 138Z", "cream", `stroke="${k("chinaDeep")}" stroke-width="1.6"`) +
          s("M80 104Q76 120 75 136M100 102V139M120 104Q124 120 125 136", "riceShade", 4) + e(90, 100, 9, 2.4, "eggWhite");
      }
      return smallPlate() + e(100, 140, 52, 9, "sauceBrown") + p("M62 138L72 102Q100 96 128 102L138 138Q100 146 62 138Z", "riceYellow") +
        p("M116 100Q124 101 128 102L138 138Q130 141 122 142Z", "curry", 'opacity=".35"') +
        e(100, 101, 28, 6, "sauceBrown") + p("M76 102Q78 112 82 110Q84 104 90 104Z", "sauceBrown") + p("M112 104Q116 116 120 113Q121 106 124 103Z", "sauceBrown") +
        e(92, 100, 8, 2, "bread", 'opacity=".6"');
    },
    slots: [{ x: 100, y: 96, scale: 0.75, rotation: 0, role: "main" }, { x: 76, y: 104, scale: 0.6, rotation: -10, role: "side" }, { x: 124, y: 102, scale: 0.6, rotation: 10, role: "garnish" }],
  },
  cup: {
    name: "Cup", fills: ["milk_tea", "coffee", "matcha", "mango", "milk", "ube", "ice", "tea", "red", "milk_boba", "fruit_boba"],
    back: (f) => {
      const drink = { milk_tea: "milkTea", coffee: "coffee", matcha: "matcha", mango: "mango", milk: "cream", ube: "ube", ice: "ice", tea: "breadCrust", red: "berry", milk_boba: "milkTea", fruit_boba: "mango" }[f];
      return shadow(100, 168, 34, 6) + p("M62 58H138L128 164H72Z", "glass") + p("M65 80H135L127.5 160H72.5Z", drink) +
        (f === "ice" ? [[86, 100], [108, 96], [96, 120], [116, 128], [84, 140]].map(([x, y]) => rr(x - 8, y - 8, 16, 16, 4, "eggWhite", 'opacity=".75"')).join("") : "") +
        s("M114 34L106 152", "straw", 6) +
        (f.endsWith("_boba") ? [[80, 152], [92, 154], [104, 153], [116, 152], [77, 141], [88, 143], [100, 142], [112, 142], [122, 141], [84, 131], [96, 132], [108, 131]].map(([x, y]) => c(x, y, 5.6, "boba") + c(x - 1.8, y - 1.8, 1.5, "milkTea")).join("") : "");
    },
    front: () => p("M62 58H138L128 164H72Z", "glass", 'opacity=".18"') + s("M70 66L78 156", "eggWhite", 3, 'opacity=".7"') + e(100, 58, 38, 5, "glass", `stroke="${k("chinaDeep")}" stroke-width="1.4" fill-opacity=".5"`),
    slots: [{ x: 100, y: 70, scale: 0.8, rotation: 0, role: "top" }, { x: 80, y: 72, scale: 0.55, rotation: -12, role: "garnish" }, { x: 100, y: 144, scale: 0.85, rotation: 0, role: "bottom" }],
  },
  mug: {
    name: "Mug", fills: ["clear", "coffee", "milky"],
    back: (f) => shadow(100, 160, 46, 7) + s("M138 98C166 92 168 134 134 134", "chinaShade", 9) +
      p("M58 88V136C58 152 72 158 98 158S138 152 138 136V88Z", "china") + p("M118 96C120 130 118 148 104 158C126 157 138 151 138 136V88Z", "chinaShade", 'opacity=".7"') +
      e(98, 88, 40, 11, "chinaDeep") + e(98, 89, 35, 8, { clear: "limeFlesh", coffee: "coffee", milky: "milkTea" }[f]) +
      (f === "milky" ? e(98, 89, 22, 4.6, "cream") : e(86, 87, 10, 2, "eggWhite", 'opacity=".6"')) +
      s("M84 66C78 58 90 52 84 42M108 66C102 58 114 52 108 42", "chinaDeep", 3.4, 'opacity=".8"'),
    front: () => s("M58 88a40 11 0 0 0 80 0", "china", 4),
    slots: [{ x: 98, y: 82, scale: 0.7, rotation: 0, role: "top" }, { x: 78, y: 85, scale: 0.55, rotation: -12, role: "garnish" }, { x: 118, y: 85, scale: 0.55, rotation: 12, role: "garnish" }],
  },
};

// ------------------------------------------------------------------ composition

const PLACEMATS = Object.fromEntries(Object.entries(tokens.placemat).filter(([id]) => !id.startsWith("_")));
const CUISINES = Object.keys(PLACEMATS).filter((id) => id !== "neutral");

function compose(dish, mode = "light") {
  const v = VESSELS[dish.vessel];
  if (!v) throw new Error(`unknown vessel ${dish.vessel}`);
  const fill = dish.fill ?? v.fills[0];
  if (!v.fills.includes(fill)) throw new Error(`${dish.vessel} has no fill ${fill}`);
  const toppings = dish.toppings ?? [];
  if (toppings.length > 3) throw new Error("at most 3 toppings");
  const mat = PLACEMATS[dish.placemat ?? "neutral"];
  if (!mat) throw new Error(`unknown placemat ${dish.placemat}`);
  let out = `<circle cx="100" cy="100" r="96" fill="${mat[mode]}"/>` + v.back(fill);
  toppings.forEach((t, i) => {
    const top = TOPPINGS[t];
    if (!top) throw new Error(`unknown topping ${t}`);
    const sl = v.slots[i];
    out += `<g transform="${at(sl.x, sl.y, sl.rotation, sl.scale)}">${top.draw()}</g>`;
  });
  if (v.front) out += v.front(fill);
  return out;
}

const svg = (viewBox, inner) => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${viewBox}">${inner}</svg>\n`;

// Example maps: these double as the test set for the schema and the contact sheet.
// The app draws no dish from these; scripts/gen_dish_art.py draws every catalogue dish from its ingredients.
const EXAMPLES = [
  { dish: "Pad kra pao", cuisine: "thai", map: { vessel: "rice_plate", toppings: ["chicken_pieces", "fried_egg", "basil"], placemat: "thai" } },
  { dish: "Pho bo", cuisine: "vietnamese", map: { vessel: "noodle_soup_bowl", fill: "clear", toppings: ["beef_slices", "bean_sprouts", "lime"], placemat: "vietnamese" } },
  { dish: "Tonkotsu ramen", cuisine: "japanese", map: { vessel: "noodle_soup_bowl", fill: "creamy", toppings: ["chashu", "soft_egg", "nori"], placemat: "japanese" } },
  { dish: "Bibimbap", cuisine: "korean", map: { vessel: "rice_bowl", toppings: ["beef_slices", "fried_egg", "sesame"], placemat: "korean" } },
  { dish: "Tacos al pastor", cuisine: "mexican", map: { vessel: "taco", toppings: ["pulled_pork", "red_onion", "cilantro"], placemat: "mexican" } },
  { dish: "Cheeseburger", cuisine: "american", map: { vessel: "burger", toppings: ["melted_cheese", "tomato", "lettuce"], placemat: "american" } },
  { dish: "Margherita slice", cuisine: "italian", map: { vessel: "slice", toppings: ["basil"], placemat: "italian" } },
  { dish: "Spaghetti and meatballs", cuisine: "italian", map: { vessel: "noodle_plate", fill: "red", toppings: ["meatballs", "basil", "cheese_shreds"], placemat: "italian" } },
  { dish: "Doro wat", cuisine: "ethiopian", map: { vessel: "flatbread", fill: "injera", toppings: ["chicken_pieces", "soft_egg", "red_onion"], placemat: "ethiopian" } },
  { dish: "Chicken shawarma", cuisine: "middle_eastern", map: { vessel: "wrap", toppings: ["chicken_pieces", "white_drizzle", "tomato"], placemat: "middle_eastern" } },
  { dish: "Banh mi", cuisine: "vietnamese", map: { vessel: "sandwich", toppings: ["pulled_pork", "carrot", "cilantro"], placemat: "vietnamese" } },
  { dish: "Xiao long bao", cuisine: "chinese", map: { vessel: "steamer", toppings: ["scallion"], placemat: "chinese" } },
  { dish: "Gumbo", cuisine: "cajun_creole", map: { vessel: "soup_bowl", fill: "brown", toppings: ["shrimp", "sausage", "peppers"], placemat: "cajun_creole" } },
  { dish: "Greek salad", cuisine: "greek", map: { vessel: "bowl", toppings: ["tomato", "feta", "olives"], placemat: "greek" } },
  { dish: "Halo-halo", cuisine: "filipino", map: { vessel: "cup", fill: "ube", toppings: ["ice_cream", "mango", "boba"], placemat: "filipino" } },
  { dish: "Pupusas", cuisine: "salvadoran", map: { vessel: "flatbread", fill: "pupusa", toppings: ["cabbage_slaw", "salsa"], placemat: "salvadoran" } },
  { dish: "Lomo saltado", cuisine: "peruvian", map: { vessel: "rice_plate", toppings: ["beef_slices", "fries", "tomato"], placemat: "peruvian" } },
  { dish: "Poke bowl", cuisine: "hawaiian", map: { vessel: "rice_bowl", toppings: ["tuna", "avocado", "sesame"], placemat: "hawaiian" } },
  { dish: "Tapas", cuisine: "spanish", map: { vessel: "board", toppings: ["calamari", "olives", "sausage"], placemat: "spanish" } },
  { dish: "Ropa vieja", cuisine: "cuban", map: { vessel: "rice_plate", toppings: ["beef_slices", "tomato", "peppers"], placemat: "cuban" } },
];

function schema() {
  const vesselIds = Object.keys(VESSELS);
  return {
    $schema: "https://json-schema.org/draft/2020-12/schema",
    $id: "https://github.com/jhyang21/what-should-i-eat-ios/design/glyphs/map.schema.json",
    title: "Dish glyph map",
    description: "How one dish is drawn: a vessel (with an optional fill), up to three toppings placed in the vessel's slots in order, and the placemat color. Generated by design/glyphs/build.mjs; see design/glyphs/README.md.",
    type: "object",
    additionalProperties: false,
    required: ["vessel", "toppings", "placemat"],
    properties: {
      vessel: { description: "Vessel id from glyphs.json.", enum: vesselIds },
      fill: { description: "One of the vessel's fills. Leave it out for the vessel's first fill.", type: "string" },
      toppings: {
        description: "Drawn in this order into slots 0, 1, 2. Put the main item first and the garnish last; the reveal drops them in this order.",
        type: "array", maxItems: 3, uniqueItems: true,
        items: { enum: Object.keys(TOPPINGS) },
      },
      placemat: { description: "Placemat id: the dish's cuisine id, or neutral.", enum: ["neutral", ...CUISINES] },
    },
    allOf: vesselIds.map((id) => ({
      if: { properties: { vessel: { const: id } }, required: ["vessel"] },
      then: { properties: { fill: { enum: VESSELS[id].fills } } },
    })),
  };
}

function index() {
  return {
    _rule: "Generated by design/glyphs/build.mjs. Grid 200 x 200; placemat circle r 96 at (100,100). Toppings are drawn in a 48 x 48 box centred on (0,0); a slot places that box at (x, y) with scale and rotation in degrees. Draw order: placemat, vessel back, toppings in slot order, vessel front.",
    grid: { size: 200, placemat: { cx: 100, cy: 100, r: 96 }, toppingBox: 48 },
    vessels: Object.fromEntries(Object.entries(VESSELS).map(([id, v]) => [id, {
      name: v.name, fills: v.fills, hasFront: !!v.front,
      files: Object.fromEntries(v.fills.map((f) => [f, { back: `vessels/${id}.${f}.back.svg`, front: v.front ? `vessels/${id}.${f}.front.svg` : null }])),
      slots: v.slots,
    }])),
    toppings: Object.fromEntries(Object.entries(TOPPINGS).map(([id, t]) => [id, { name: t.name, group: t.group, rim: !!t.rim, file: `toppings/${id}.svg` }])),
  };
}

// ------------------------------------------------------------------ contact sheet

function contact() {
  const face = (file, family, weight) =>
    `@font-face{font-family:"${family}";src:url("../fonts/${file}") format("truetype");font-weight:${weight};}`;
  const tile = (inner, label, sub, size) =>
    `<figure style="width:${Math.max(size, 84)}px"><svg viewBox="0 0 200 200" width="${size}" height="${size}">${inner}</svg><figcaption>${label}${sub ? `<small>${sub}</small>` : ""}</figcaption></figure>`;
  const toppingTile = (id, t, mode) =>
    `<figure style="width:84px"><svg viewBox="-28 -28 56 56" width="72" height="72"><circle r="27.5" fill="${PLACEMATS.neutral[mode]}"/>${t.draw()}</svg><figcaption>${id}<small>${t.group}</small></figcaption></figure>`;
  const section = (mode) => {
    const vessels = Object.entries(VESSELS).flatMap(([id, v]) => v.fills.map((f, i) =>
      tile(compose({ vessel: id, fill: f, placemat: CUISINES[(Object.keys(VESSELS).indexOf(id) * 3 + i) % CUISINES.length] }, mode), id, f, 96)));
    const tops = Object.entries(TOPPINGS).map(([id, t]) => toppingTile(id, t, mode));
    const dishes44 = EXAMPLES.map((x) => tile(compose(x.map, mode), x.dish, x.cuisine, 44)).join("");
    const dishes120 = EXAMPLES.map((x) => tile(compose(x.map, mode), x.dish, "", 120)).join("");
    return `<section class="${mode}">
      <h2>${mode === "light" ? "Light" : "Dark"} · ${Object.keys(VESSELS).length} vessels (every fill) · ${Object.keys(TOPPINGS).length} toppings</h2>
      <h3>Dishes at 44 pt (answer-tile size floor)</h3><div class="row">${dishes44}</div>
      <h3>Dishes at 120 pt</h3><div class="row">${dishes120}</div>
      <h3>Vessels</h3><div class="row">${vessels.join("")}</div>
      <h3>Toppings (own 48-unit box, shown at 72 pt)</h3><div class="row">${tops.join("")}</div>
    </section>`;
  };
  return `<!doctype html><meta charset="utf-8"><title>Plateful glyphs</title>
<style>
${face("BricolageGrotesque-Regular.ttf", "BG", 400)}${face("BricolageGrotesque-Medium.ttf", "BG", 500)}${face("BricolageGrotesque-Bold.ttf", "BG", 700)}${face("BricolageGrotesqueDisplay-Bold.ttf", "BGD", 700)}
body{margin:0;font-family:BG,sans-serif;}
section{padding:28px 32px 36px}
.light{background:${tokens.color.light.background};color:${tokens.color.light.textPrimary}}
.dark{background:${tokens.color.dark.background};color:${tokens.color.dark.textPrimary}}
h2{font-family:BGD;font-weight:700;font-size:30px;letter-spacing:-.02em;margin:0 0 8px}
h3{font-weight:700;font-size:13px;letter-spacing:.06em;text-transform:uppercase;margin:22px 0 10px;opacity:.8}
.row{display:flex;flex-wrap:wrap;gap:14px 10px;align-items:flex-end}
figure{margin:0;display:flex;flex-direction:column;align-items:center}
figcaption{font-size:11px;font-weight:500;text-align:center;margin-top:4px;line-height:1.2}
small{display:block;opacity:.65;font-size:10px}
</style>
${section("light")}${section("dark")}
`;
}

// ------------------------------------------------------------------ write / check

const outputs = new Map();
for (const [id, v] of Object.entries(VESSELS)) {
  for (const f of v.fills) {
    outputs.set(`vessels/${id}.${f}.back.svg`, svg("0 0 200 200", v.back(f)));
    if (v.front) outputs.set(`vessels/${id}.${f}.front.svg`, svg("0 0 200 200", v.front(f)));
  }
}
for (const [id, t] of Object.entries(TOPPINGS)) outputs.set(`toppings/${id}.svg`, svg("-24 -24 48 48", t.draw()));
for (const x of EXAMPLES) compose(x.map); // throws on a bad example
outputs.set("glyphs.json", JSON.stringify(index(), null, 2) + "\n");
outputs.set("map.schema.json", JSON.stringify(schema(), null, 2) + "\n");
outputs.set("examples.json", JSON.stringify(EXAMPLES, null, 2) + "\n");
outputs.set("contact.html", contact());

let stale = 0;
const expected = new Set(outputs.keys());
for (const dir of ["vessels", "toppings"]) {
  const full = join(HERE, dir);
  if (!existsSync(full)) continue;
  for (const f of readdirSync(full)) {
    const rel = `${dir}/${f}`;
    if (!expected.has(rel)) {
      if (CHECK) { console.error(`extra: ${rel}`); stale++; } else rmSync(join(full, f));
    }
  }
}
for (const [rel, text] of outputs) {
  const full = join(HERE, rel);
  if (CHECK) {
    const cur = existsSync(full) ? readFileSync(full, "utf8").replace(/\r\n/g, "\n") : null;
    if (cur !== text) { console.error(`stale: design/glyphs/${rel}`); stale++; }
  } else {
    mkdirSync(dirname(full), { recursive: true });
    writeFileSync(full, text);
  }
}
const vesselFiles = [...outputs.keys()].filter((x) => x.startsWith("vessels/")).length;
console.log(`${Object.keys(VESSELS).length} vessels (${vesselFiles} files), ${Object.keys(TOPPINGS).length} toppings, ${EXAMPLES.length} examples${CHECK ? (stale ? `, ${stale} stale` : ", up to date") : ", written"}`);
process.exit(stale ? 1 : 0);
