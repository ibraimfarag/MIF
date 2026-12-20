/* Landing-page checks: referenced local assets exist, and every
   translatable string carries both Arabic and English.
   Run: node site/test.mjs */
import { readFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = dirname(fileURLToPath(import.meta.url));
const html = readFileSync(join(root, "index.html"), "utf8");
const css = readFileSync(join(root, "styles.css"), "utf8");
let failures = 0;
const fail = (msg) => { failures++; console.error("FAIL", msg); };

for (const [, ref] of html.matchAll(/(?:src|href)="(?!https?:|#)([^"]+)"/g)) {
  if (!existsSync(join(root, ref))) fail(`missing asset referenced by index.html: ${ref}`);
}
for (const [, ref] of css.matchAll(/url\("([^"]+)"\)/g)) {
  if (!existsSync(join(root, ref))) fail(`missing asset referenced by styles.css: ${ref}`);
}

const arCount = (html.match(/data-ar=/g) || []).length;
const enCount = (html.match(/data-en=/g) || []).length;
if (arCount === 0 || arCount !== enCount) {
  fail(`i18n parity: ${arCount} data-ar vs ${enCount} data-en`);
}
for (const [, ar, en] of html.matchAll(/data-ar="([^"]*)" data-en="([^"]*)"/g)) {
  if (!ar.trim() || !en.trim()) fail("empty translation string");
}

const screens = [...html.matchAll(/data-screen="([^"]+)"/g)].map((m) => m[1]);
const sectionScreens = [...html.matchAll(/<section[^>]*data-screen="([^"]+)"/g)].map((m) => m[1]);
for (const name of sectionScreens) {
  if (screens.filter((s) => s === name).length < 2) {
    fail(`section screen "${name}" has no travelling-window image`);
  }
}

if (!html.includes("© 2026 KullWorks")) fail("missing © 2026 KullWorks");
if (!css.includes("prefers-reduced-motion")) fail("missing reduced-motion fallback");

if (failures) { console.error(`${failures} check(s) failed`); process.exit(1); }
console.log(`OK: assets present, ${arCount} AR/EN strings, ${sectionScreens.length} sections`);
