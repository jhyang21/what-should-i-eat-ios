// Neutral placeholder map (not a real place). Colors come from the direction's
// --c-map-* tokens. style: "fill" (blocks + parks) or "line" (roads only).
window.placeholderMap = function ({ w, h, style = "fill", roadW = 9, majorW = 16, labels = [[20, 174, "Main St", 0], [170, 266, "Orchard St", 0], [24, 314, "Harbor Ave", -32]], pins = [], you, pin }) {
  const c = (n) => `var(--c-map-${n})`;
  const out = [`<svg class="pmap" viewBox="0 0 ${w} ${h}" width="${w}" height="${h}" role="img" aria-label="Map placeholder showing three places near you">`];
  out.push(`<rect width="${w}" height="${h}" fill="${c("land")}"/>`);
  // water in one corner, park blob
  out.push(`<path d="M${w * 0.72} ${h} C${w * 0.78} ${h * 0.82} ${w * 0.9} ${h * 0.76} ${w} ${h * 0.7} V${h}z" fill="${c("water")}"/>`);
  if (style === "fill") {
    // blocks
    for (let y = -20; y < h; y += 92) for (let x = -30; x < w; x += 104) {
      const jx = ((x * 7 + y * 3) % 13) - 6, jy = ((x * 5 + y) % 11) - 5;
      out.push(`<rect x="${x + 12 + jx}" y="${y + 12 + jy}" width="80" height="68" rx="10" fill="${c("block")}"/>`);
    }
    out.push(`<path d="M${w * 0.06} ${h * 0.52} c40 -30 110 -20 120 18 s-40 60 -90 48 s-60 -40 -30 -66z" fill="${c("park")}"/>`);
  } else {
    out.push(`<path d="M${w * 0.06} ${h * 0.52} c40 -30 110 -20 120 18 s-40 60 -90 48 s-60 -40 -30 -66z" fill="${c("park")}"/>`);
  }
  // roads: a loose grid + one diagonal avenue
  const road = (d, wd, col) => `<path d="${d}" fill="none" stroke="${col}" stroke-width="${wd}" stroke-linecap="round"/>`;
  for (let x = 96; x < w; x += 104) out.push(road(`M${x} -10 V${h + 10}`, roadW, c("road")));
  for (let y = 88; y < h; y += 92) out.push(road(`M-10 ${y} H${w + 10}`, roadW, c("road")));
  out.push(road(`M-20 ${h * 0.86} L${w + 20} ${h * 0.18}`, majorW, c("road-major")));
  if (labels && labels.length) {
    const lab = (x, y, t, r = 0) => `<text x="${x}" y="${y}" transform="rotate(${r} ${x} ${y})" font-family="ChromeUI, system-ui" font-size="11" font-weight="600" letter-spacing=".02em" fill="${c("label")}">${t}</text>`;
    labels.forEach(([x, y, t, r]) => out.push(lab(x, y, t, r)));
  }
  if (you) out.push(`<circle cx="${you[0]}" cy="${you[1]}" r="18" fill="${c("you")}" opacity=".18"/><circle cx="${you[0]}" cy="${you[1]}" r="8" fill="${c("you")}" stroke="${c("road")}" stroke-width="3"/>`);
  pins.forEach(([x, y, n]) => out.push(pin(x, y, n)));
  out.push(`</svg>`);
  return out.join("");
};
