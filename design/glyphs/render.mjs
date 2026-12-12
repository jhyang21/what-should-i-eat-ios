// Renders design/glyphs/contact.html to contact-sheet.png (light above dark).
// Needs Playwright: run `npm install` in design/ once, then
//   node design/glyphs/build.mjs && node design/glyphs/render.mjs [--crop out.png x y w h]
import { chromium } from "playwright";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1600, height: 1000 }, deviceScaleFactor: Number(process.env.SCALE ?? 1) });
await page.goto(pathToFileURL(join(HERE, "contact.html")).href);
await page.evaluate(() => document.fonts.ready);
if (args[0] === "--crop") {
  const [out, x, y, w, h] = args.slice(1);
  await page.screenshot({ path: out, clip: { x: +x, y: +y, width: +w, height: +h }, fullPage: true });
} else {
  await page.screenshot({ path: join(HERE, "contact-sheet.png"), fullPage: true });
}
await browser.close();
