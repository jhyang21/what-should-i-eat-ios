// Plateful glyph system: a dish = cuisine placemat + vessel + topping layers.
// Drawn on a 200 x 200 grid. Vessel sits on a baseline near y = 150.
// Layers carry classes l0..l4 so the reveal can "plate" them in order.
// In the app this becomes a SwiftUI Canvas fed by catalogue data:
//   { "vessel": "ricePlate", "toppings": ["minced:chicken","friedEgg","basil","chili"], "cuisine": "thai" }
(function () {
  const g = (n) => `var(--g-${n})`;
  const mat = (cu) => `<circle class="mat" cx="100" cy="100" r="96" fill="var(--cu-${cu})"/>`;
  const shadow = (cx, cy, rx, ry) => `<ellipse cx="${cx}" cy="${cy}" rx="${rx}" ry="${ry}" fill="${g("ink")}" opacity=".13"/>`;

  // ---------- vessels ----------
  const plate = () => `<g class="l0">${shadow(100, 152, 74, 14)}
    <ellipse cx="100" cy="146" rx="74" ry="19" fill="${g("china-shade")}"/>
    <ellipse cx="100" cy="141" rx="74" ry="18" fill="${g("china")}"/>
    <ellipse cx="100" cy="141" rx="56" ry="12" fill="${g("china-shade")}" opacity=".55"/></g>`;
  const bowlBack = () => `<g class="l0">${shadow(100, 170, 46, 8)}
    <path d="M78 160h44l-3 10H81z" fill="${g("china-shade")}"/>
    <path d="M30 104c0 36 31 62 70 62s70-26 70-62z" fill="${g("china")}"/>
    <path d="M146 104c0 30-18 54-46 62 39 0 70-26 70-62z" fill="${g("china-shade")}" opacity=".7"/>
    <ellipse cx="100" cy="104" rx="70" ry="15" fill="${g("china-shade")}"/></g>`;
  const bowlLip = () => `<path class="l0" d="M30 104a70 15 0 0 0 140 0" fill="none" stroke="${g("china")}" stroke-width="5"/>`;

  // ---------- toppings ----------
  const leaf = (x, y, r, s = 1, c = "basil") =>
    `<path transform="translate(${x} ${y}) rotate(${r}) scale(${s})" d="M0 0c6-9 18-9 24 0-6 9-18 9-24 0z" fill="${g(c)}"/>`;
  const chiliRing = (x, y, s = 1) => `<circle cx="${x}" cy="${y}" r="${4.5 * s}" fill="none" stroke="${g("chili")}" stroke-width="${3 * s}"/>`;
  const egg = (x, y, s = 1) => `<g transform="translate(${x} ${y}) scale(${s})">
    <path d="M-26 2c-4-12 8-20 18-19 6-9 22-8 27 1 10 1 14 12 6 19 2 9-10 14-18 10-8 7-24 5-27-3-9 0-12-5-6-8z" fill="${g("egg-white")}"/>
    <path d="M-20 6c6 3 30 3 38-2" fill="none" stroke="${g("china-shade")}" stroke-width="2" stroke-linecap="round"/>
    <circle cx="0" cy="-2" r="10" fill="${g("yolk")}"/><circle cx="-3.5" cy="-5.5" r="3" fill="#fff" opacity=".7"/></g>`;
  const minced = (cx, cy, c = "chicken") => {
    const pts = [[-26, 4, 8], [-12, -4, 9], [4, -6, 8], [18, -1, 9], [30, 6, 7], [-18, 10, 7], [0, 8, 9], [16, 11, 8], [-4, 16, 6], [26, 14, 6]];
    return pts.map(([x, y, r]) => `<circle cx="${cx + x}" cy="${cy + y}" r="${r}" fill="${g(c)}"/>`).join("") +
      pts.slice(0, 6).map(([x, y]) => `<circle cx="${cx + x + 3}" cy="${cy + y + 2}" r="2.2" fill="${g("ink")}" opacity=".22"/>`).join("");
  };
  const riceDome = (x0, x1, top, base = 140) => {
    const m = (x0 + x1) / 2, w = (x1 - x0) / 2;
    const k = top + (base - top) * 0.22;
    return `<path d="M${x0} ${base}C${x0} ${k} ${m - w * 0.55} ${top} ${m} ${top}C${m + w * 0.55} ${top} ${x1} ${k} ${x1} ${base}z" fill="${g("rice")}"/>` +
      [[-0.5, 0.45], [-0.15, 0.25], [0.2, 0.5], [0.45, 0.7], [-0.3, 0.75], [0.05, 0.8]].map(([fx, fy]) =>
        `<path d="M${m + fx * w} ${top + fy * (base - top)}l5-2" stroke="${g("china-shade")}" stroke-width="2.4" stroke-linecap="round"/>`).join("");
  };
  const noodles = (y) => [0, 1, 2, 3].map((i) =>
    `<path d="M${50 + i * 4} ${y + i * 3}c14-8 22 8 36 0s22 8 36 0 18 6 26 2" fill="none" stroke="${g("noodle")}" stroke-width="4" stroke-linecap="round"/>`).join("");
  const beefSlice = (x, y, r) => `<ellipse transform="rotate(${r} ${x} ${y})" cx="${x}" cy="${y}" rx="15" ry="7" fill="${g("beef")}"/><path transform="rotate(${r} ${x} ${y})" d="M${x - 9} ${y - 1}h18" stroke="#fff" stroke-opacity=".3" stroke-width="2" stroke-linecap="round"/>`;
  const sticks = (x, y, n, c, r = 0, len = 16) => Array.from({ length: n }, (_, i) =>
    `<path transform="rotate(${r + i * 9 - n * 4} ${x} ${y})" d="M${x - len / 2 + i * 2} ${y + i * 2}h${len}" stroke="${g(c)}" stroke-width="4.5" stroke-linecap="round"/>`).join("");
  const shrimp = (x, y, r = 0) => `<g transform="translate(${x} ${y}) rotate(${r})"><path d="M-10 4a11 11 0 1 1 14 6" fill="none" stroke="${g("shrimp")}" stroke-width="7" stroke-linecap="round"/><path d="M-6-4l3 2M0-8l1 3M6-6l-1 3" stroke="#fff" stroke-opacity=".5" stroke-width="1.6" stroke-linecap="round"/></g>`;
  const frill = (x0, x1, y) => { let d = `M${x0} ${y}`; for (let x = x0; x < x1; x += 12) d += `q6-12 12 0`; return `<path d="${d}" fill="none" stroke="${g("lettuce")}" stroke-width="7" stroke-linecap="round" stroke-linejoin="round"/>`; };

  // ---------- dishes (vessel + layered toppings) ----------
  const DISH = {
    // Thai basil chicken: rice plate, minced chicken, fried egg, basil, chili
    krapao: (cu = "thai") => mat(cu) + plate() +
      `<g class="l1">${riceDome(44, 118, 94)}</g>` +
      `<g class="l2">${minced(124, 124)}</g>` +
      `<g class="l3">${egg(100, 104, 1)}</g>` +
      `<g class="l4">${leaf(54, 112, -40, 1.05)}${leaf(132, 98, -150, 1)}${leaf(140, 120, 20, .85, "herb")}${chiliRing(146, 132)}${chiliRing(70, 126, .85)}</g>`,
    // Beef pho: soup bowl, broth, noodles, beef, herbs, chili
    pho: (cu = "vietnamese") => mat(cu) + bowlBack() +
      `<g class="l1"><ellipse cx="100" cy="105" rx="62" ry="11" fill="${g("broth")}"/>${noodles(98)}</g>` +
      `<g class="l2">${beefSlice(70, 100, -12)}${beefSlice(124, 99, 14)}</g>` +
      `<g class="l3">${leaf(88, 94, -30, .9, "herb")}${leaf(104, 96, 200, .8)}${sticks(140, 96, 2, "sprout", -20, 14)}</g>` +
      `<g class="l4">${chiliRing(112, 104)}${chiliRing(58, 106, .8)}</g>` + bowlLip(),
    // Bibimbap: rice bowl, sectioned toppings, egg, chili paste
    bibimbap: (cu = "korean") => mat(cu) + bowlBack() +
      `<g class="l1"><ellipse cx="100" cy="102" rx="62" ry="14" fill="${g("rice")}"/></g>` +
      `<g class="l2">${sticks(62, 98, 3, "carrot", -10)}${sticks(134, 98, 3, "cucumber", 12)}${sticks(98, 110, 3, "sprout", 4, 14)}<ellipse cx="80" cy="108" rx="13" ry="6" fill="${g("beef")}"/></g>` +
      `<g class="l3">${egg(104, 92, .72)}</g>` +
      `<g class="l4"><circle cx="124" cy="110" r="6" fill="${g("chili")}"/></g>` + bowlLip(),
    // Shrimp tacos: handheld shell, lettuce, shrimp
    tacos: (cu = "mexican") => mat(cu) + `<g class="l0">${shadow(100, 150, 56, 9)}</g>` +
      `<g class="l0"><path d="M44 78a56 62 0 0 0 112 0z" fill="${g("tortilla")}" opacity=".55"/></g>` +
      `<g class="l1">${frill(50, 150, 80)}</g>` +
      `<g class="l2">${shrimp(76, 70, -20)}${shrimp(102, 64, 10)}${shrimp(128, 70, 40)}</g>` +
      `<g class="l0"><path d="M44 78a56 62 0 0 0 112 0" fill="none" stroke="${g("tortilla")}" stroke-width="15" stroke-linecap="round"/><path d="M54 84a46 50 0 0 0 92 0" fill="none" stroke="${g("ink")}" stroke-opacity=".14" stroke-width="3" stroke-linecap="round"/></g>` +
      `<g class="l4"><circle cx="90" cy="80" r="3" fill="#fff"/><circle cx="116" cy="82" r="3" fill="#fff"/>${leaf(110, 58, -60, .6, "herb")}${chiliRing(64, 86, .8)}</g>`,
    // Question: noodles lifted by chopsticks
    noodleLift: (cu = "neutral") => mat(cu) + bowlBack() +
      `<g class="l1"><ellipse cx="100" cy="105" rx="62" ry="11" fill="${g("broth")}"/>${noodles(100)}</g>` +
      `<g class="l2">${[0, 1, 2, 3].map((i) => `<path d="M${94 + i * 5} 48c-6 14 6 24 0 38s4 14 0 22" fill="none" stroke="${g("noodle")}" stroke-width="4" stroke-linecap="round"/>`).join("")}</g>` +
      `<g class="l3"><path d="M150 14 96 54M160 22 104 58" stroke="${g("ink")}" stroke-width="5" stroke-linecap="round"/></g>` +
      `<g class="l4">${leaf(64, 100, -20, .8, "herb")}</g>` + bowlLip(),
    // Question: a mound of rice
    rice: (cu = "neutral") => mat(cu) + plate() +
      `<g class="l1">${riceDome(54, 146, 72)}</g>` +
      `<g class="l4">${leaf(118, 80, -30, .7, "herb")}</g>`,
    // System sheet extras
    dumplings: (cu = "japanese") => mat(cu) + plate() +
      `<g class="l1">${[[66, 126], [100, 118], [134, 126]].map(([x, y]) => `<path d="M${x - 24} ${y}c0-26 48-26 48 0z" fill="${g("rice")}"/><path d="M${x - 14} ${y - 12}q4 6 7 0q4 6 7 0q4 6 7 0" fill="none" stroke="${g("china-shade")}" stroke-width="2.4" stroke-linecap="round"/><path d="M${x - 24} ${y}h48" stroke="${g("chicken")}" stroke-width="4" stroke-linecap="round" opacity=".7"/>`).join("")}</g>` +
      `<g class="l4">${leaf(96, 92, -90, .5, "herb")}</g>`,
    sandwich: (cu = "american") => mat(cu) + `<g class="l0">${shadow(100, 152, 62, 10)}<rect x="44" y="128" width="112" height="20" rx="8" fill="${g("tortilla")}"/></g>` +
      `<g class="l1">${frill(46, 154, 124)}<rect x="48" y="108" width="104" height="12" rx="6" fill="${g("chili")}"/><path d="M46 104h108l-8 8H54z" fill="${g("yolk")}"/></g>` +
      `<g class="l2"><rect x="50" y="94" width="100" height="10" rx="5" fill="${g("chicken")}"/></g>` +
      `<g class="l3"><path d="M42 92c0-30 22-42 58-42s58 12 58 42z" fill="${g("tortilla")}"/><path d="M70 66l4 2M96 60l4 1M124 66l4 2M84 76l4 1M112 76l4 1" stroke="${g("rice")}" stroke-width="2.6" stroke-linecap="round"/></g>`,
    skewer: (cu = "indian") => mat(cu) + plate() +
      `<g class="l1"><path d="M30 150 170 78" stroke="${g("china-shade")}" stroke-width="5" stroke-linecap="round"/></g>` +
      `<g class="l2">${[[62, 133, "chicken"], [88, 120, "chili"], [114, 107, "chicken"], [140, 94, "lettuce"]].map(([x, y, c]) => `<rect x="${x - 12}" y="${y - 12}" width="24" height="24" rx="7" transform="rotate(-27 ${x} ${y})" fill="${g(c)}"/>`).join("")}</g>`,
    slice: (cu = "italian") => mat(cu) + `<g class="l0">${shadow(100, 152, 60, 10)}</g>` +
      `<g class="l1"><path d="M46 70 158 92 70 150z" fill="${g("yolk")}"/><path d="M46 70 158 92" stroke="${g("tortilla")}" stroke-width="14" stroke-linecap="round"/></g>` +
      `<g class="l2"><circle cx="86" cy="98" r="9" fill="${g("chili")}"/><circle cx="114" cy="106" r="8" fill="${g("chili")}"/><circle cx="82" cy="126" r="7" fill="${g("chili")}"/>${leaf(96, 116, 10, .55)}</g>`,
  };

  window.glyph = function (name, cuisine, label) {
    const body = DISH[name](cuisine);
    return `<svg class="glyph" viewBox="0 0 200 200" role="img" aria-label="${label || name}">${body}</svg>`;
  };
  // Replace <i data-glyph="krapao" data-cu="thai" data-label="..."> with SVG.
  window.drawGlyphs = function (root) {
    root.querySelectorAll("i[data-glyph]").forEach((el) => {
      const w = document.createElement("span");
      w.className = "gl" + (el.className ? " " + el.className : "");
      w.innerHTML = window.glyph(el.dataset.glyph, el.dataset.cu || undefined, el.dataset.label);
      el.replaceWith(w);
    });
  };
})();
