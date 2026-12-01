// #478 replay. Usage: node replay.mjs BUILD OUT MODE(before|after)
// Native pointer moves/clicks only. Records each check; MODE=after exits 1 on any failed check.
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const { chromium } = require('../tools-330/node_modules/playwright-core');
const [buildArg, outArg, mode] = process.argv.slice(2);
const buildRoot = path.resolve(buildArg);
const outDir = path.resolve(outArg);
fs.mkdirSync(outDir, { recursive: true });
const types = { '.js': 'application/javascript', '.mjs': 'application/javascript', '.wasm': 'application/wasm', '.html': 'text/html', '.json': 'application/json', '.css': 'text/css', '.ttf': 'font/ttf', '.otf': 'font/otf', '.png': 'image/png' };
const server = http.createServer((req, res) => {
  const route = new URL(req.url, 'http://localhost').pathname;
  const file = path.resolve(buildRoot, '.' + (route === '/' ? '/index.html' : decodeURIComponent(route)));
  if (!file.startsWith(buildRoot + path.sep) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': types[path.extname(file)] || 'application/octet-stream', 'Cache-Control': 'no-store' });
  fs.createReadStream(file).pipe(res);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const port = server.address().port;
const home = fs.mkdtempSync(path.join(os.tmpdir(), 'chrome478-'));
const browser = await chromium.launch({ executablePath: '/usr/bin/google-chrome', headless: true, args: ['--no-sandbox', '--enable-unsafe-swiftshader'], env: { ...process.env, HOME: home, XDG_CONFIG_HOME: home, XDG_CACHE_HOME: home } });
const result = { mode, scenarios: {}, errors: [], blocked: [] };
let page, cur;
const check = (name, ok, detail) => { cur.checks.push({ name, ok: !!ok, ...(detail === undefined ? {} : { detail }) }); };
const shot = async (name) => { const f = `${mode}-${name}.png`; await page.screenshot({ path: path.join(outDir, f) }); cur.shots.push(f); };
const sem = () => page.evaluate(() => {
  const roots = [document]; const pane = document.querySelector('flt-glass-pane'); if (pane?.shadowRoot) roots.push(pane.shadowRoot);
  const out = [];
  for (const root of roots) for (const el of root.querySelectorAll('flt-semantics')) {
    const label = (el.getAttribute('aria-label') || el.textContent || '').trim(); const role = el.getAttribute('role') || '';
    const r = el.getBoundingClientRect(); if (r.width > 0 && r.height > 0) out.push({ role, label, x: r.x, y: r.y, w: r.width, h: r.height });
  }
  return out;
});
const settle = (ms = 500) => page.waitForTimeout(ms);
const move = async (x, y) => { await page.mouse.move(x, y, { steps: 10 }); await settle(450); };
const click = async (x, y) => { await move(x, y); await page.mouse.down(); await page.mouse.up(); await settle(700); };
const center = (n) => [n.x + n.w / 2, n.y + n.h / 2];
const inside = (n, b) => n.x >= b.x - 0.5 && n.x + n.w <= b.x + b.w + 0.5 && n.y >= b.y - 0.5 && n.y + n.h <= b.y + b.h + 0.5;
async function row(labelStart, pane) {
  const nodes = await sem();
  const rows = nodes.filter((n) => n.role === 'group' && (labelStart instanceof RegExp ? labelStart.test(n.label) : n.label.startsWith(labelStart)) && n.h <= 60 && (!pane || (n.x >= pane[0] && n.x < pane[1])));
  return { nodes, row: rows[0] };
}
// The arrow is the row's rightmost unlabeled 32x32 button at rest.
function restingArrow(nodes, r) {
  const btns = nodes.filter((n) => n.role === 'button' && n.label === '' && Math.round(n.w) === 32 && Math.round(n.h) === 32 && inside(n, r));
  btns.sort((a, b) => b.x - a.x); return btns[0];
}
// Re-find a row by its vertical position (hover can change a row's semantics label).
async function rowAtY(y, pane) {
  const nodes = await sem();
  const rows = nodes.filter((n) => n.role === 'group' && n.h <= 60 && n.y <= y && n.y + n.h >= y && n.x >= pane[0] && n.x < pane[1]);
  rows.sort((a, b) => a.h - b.h); return { nodes, row: rows[0] };
}
// Dark (glyph) pixels in a small box: counts the arrow triangle, excludes neighbouring icons.
async function darkPixels(x, y, w, h) {
  const b64 = (await page.screenshot({ clip: { x, y, width: w, height: h } })).toString('base64');
  return page.evaluate(async (src) => {
    const img = new Image(); img.src = 'data:image/png;base64,' + src; await img.decode();
    const c = document.createElement('canvas'); c.width = img.width; c.height = img.height;
    const g = c.getContext('2d'); g.drawImage(img, 0, 0);
    const d = g.getImageData(0, 0, c.width, c.height).data; let n = 0;
    for (let i = 0; i < d.length; i += 4) if (0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2] < 110) n++;
    return n;
  }, b64);
}
// Pixels of a small box as [r,g,b] triples.
async function pixels(x, y, w, h) {
  const b64 = (await page.screenshot({ clip: { x, y, width: w, height: h } })).toString('base64');
  return page.evaluate(async (src) => {
    const img = new Image(); img.src = 'data:image/png;base64,' + src; await img.decode();
    const c = document.createElement('canvas'); c.width = img.width; c.height = img.height;
    const g = c.getContext('2d'); g.drawImage(img, 0, 0);
    const d = g.getImageData(0, 0, c.width, c.height).data; const out = [];
    for (let i = 0; i < d.length; i += 4) out.push([d[i], d[i + 1], d[i + 2]]);
    return out;
  }, b64);
}
// Anchoring: the 4px just left of the arrow is the status chip (non-background ink), not
// empty row background. Background is sampled from the row's left padding at the same height.
async function anchorInk(arrow, r) {
  const ay = Math.round(arrow.y + arrow.h / 2);
  const bg = await pixels(Math.round(r.x + 1), ay - 6, 4, 12);
  const mean = [0, 1, 2].map((k) => bg.reduce((a, p) => a + p[k], 0) / bg.length);
  const strip = await pixels(Math.round(arrow.x) - 4, ay - 6, 4, 12);
  return strip.filter((p) => Math.abs(p[0] - mean[0]) + Math.abs(p[1] - mean[1]) + Math.abs(p[2] - mean[2]) > 30).length;
}
const glyph = (ax, ay) => darkPixels(Math.round(ax - 5), Math.round(ay - 8), 13, 16);
const labelsIn = (nodes, text, pane) => nodes.filter((n) => n.label.split('\n')[0] === text && n.x >= pane[0] && n.x < pane[1]);
async function hasChild(text, pane) { return labelsIn(await sem(), text, pane).length > 0; }

// Rest on the arrow, click to expand, click to collapse, all at the resting point.
async function toggle(tag, rowLabel, childLabel, pane, expectActions, dx = 0) {
  await page.keyboard.press('Escape'); await move(150, 760);
  const { nodes, row: r } = await row(rowLabel, pane);
  check(`${tag}: row found`, r, r ? rowLabel : { rowLabel, groups: nodes.filter((n) => n.role === 'group' && n.h <= 60).map((n) => [n.label.slice(0, 40), Math.round(n.x), Math.round(n.y)]) });
  if (!r) return;
  // Hover actions can stay up after the pointer leaves, so the arrow's resting box is taken
  // from the row's first visit on a fresh page and reused for later passes.
  cur.rest = cur.rest || {};
  const key = String(rowLabel);
  const arrow = cur.rest[key] ? nodes.find((n) => n.role === 'button' && Math.abs(n.x - cur.rest[key].x) < 1 && Math.abs(n.y - cur.rest[key].y) < 1) : restingArrow(nodes, r);
  if (arrow && !cur.rest[key]) cur.rest[key] = { x: arrow.x, y: arrow.y };
  check(`${tag}: arrow visible at rest`, arrow);
  if (!arrow) return;
  const [ax, ay] = center(arrow);
  cur.arrow = cur.arrow || {}; cur.arrow[tag] = { x: Math.round(ax), y: Math.round(ay) };
  const restInk = await glyph(ax, ay);
  const restAnchor = await anchorInk(arrow, r);
  cur.arrow[tag].left = Math.round(arrow.x);
  check(`${tag}: arrow anchored to the name's chip at rest`, restAnchor >= 24, { anchorInk: restAnchor, of: 48 });
  await shot(`${tag}-0-rest`);
  const cx = ax + dx;
  cur.arrow[tag].clickX = Math.round(cx);
  await move(cx, ay);
  await shot(`${tag}-1-pointer-on-arrow`);
  const hoverInk = await glyph(ax, ay);
  check(`${tag}: arrow glyph visible while hovered`, restInk > 4 && hoverInk >= restInk * 0.6, { restInk, hoverInk });
  // While hovered the actions may cover the name's tail and chip (no reflow), so anchoring is
  // judged at rest; hovered, the arrow must not move and the actions must end before it.
  cur.arrow[tag].hoverAnchorInk = await anchorInk(arrow, r);
  const hoverNodes = await sem();
  const actionBtns = hoverNodes.filter((n) => n.role === 'button' && inside(n, r) && n.label === '' && Math.round(n.w) === 32).length - 1;
  check(`${tag}: hover actions ${expectActions ? 'shown' : 'absent'}`, expectActions ? actionBtns >= 3 : actionBtns === 0, { extraButtons: actionBtns });
  if (expectActions) {
    const others = hoverNodes.filter((n) => n.role === 'button' && inside(n, r) && n.label === '' && Math.round(n.w) === 32 && Math.abs(n.x - arrow.x) >= 1);
    const overlapping = others.filter((n) => n.x < arrow.x + arrow.w - 0.5 && n.x + n.w > arrow.x + 0.5);
    check(`${tag}: hover actions clear of the arrow`, others.length >= 3 && overlapping.length === 0, { actions: others.map((n) => [Math.round(n.x), Math.round(n.x + n.w)]), arrow: [Math.round(arrow.x), Math.round(arrow.x + arrow.w)] });
  }
  check(`${tag}: child hidden before click`, !(await hasChild(childLabel, pane)));
  await click(cx, ay);
  await shot(`${tag}-2-after-expand-click`);
  check(`${tag}: click on resting arrow expands in place`, await hasChild(childLabel, pane), childLabel);
  const after = await rowAtY(r.y + r.h / 2, pane);
  // After the click the pointer still hovers, so find the 32px button nearest the resting point.
  const arrow2 = after.row && after.nodes.filter((n) => n.role === 'button' && n.label === '' && Math.round(n.w) === 32 && inside(n, after.row)).sort((a, b) => Math.hypot(center(a)[0] - ax, center(a)[1] - ay) - Math.hypot(center(b)[0] - ax, center(b)[1] - ay))[0];
  check(`${tag}: arrow still at resting point`, arrow2 && Math.abs(center(arrow2)[0] - ax) < 1 && Math.abs(center(arrow2)[1] - ay) < 1, arrow2 && center(arrow2).map(Math.round));
  check(`${tag}: arrow glyph visible after expand`, (await glyph(ax, ay)) > 4);
  await click(cx, ay);
  await shot(`${tag}-3-after-collapse-click`);
  check(`${tag}: second click collapses`, !(await hasChild(childLabel, pane)));
}

async function actionMenu(tag, rowLabel, pane) {
  await page.keyboard.press('Escape'); await move(150, 760);
  const { nodes: restNodes, row: r0 } = await row(rowLabel, pane);
  if (!r0) { check(`${tag}: row found`, false, restNodes.filter((n) => n.role === 'group' && n.h <= 60).map((n) => [n.label.slice(0, 40), Math.round(n.x), Math.round(n.y)])); return; }
  const known = cur.rest && cur.rest[String(rowLabel)];
  const arrow = known || restingArrow(restNodes, r0);
  await move(r0.x + 60, r0.y + r0.h / 2);
  const { nodes, row: r } = await rowAtY(r0.y + r0.h / 2, pane);
  check(`${tag}: row found`, r);
  if (!r) return;
  // The hover buttons are the row's unlabeled 32px buttons other than the arrow; "more actions" is the rightmost.
  const btns = nodes.filter((n) => n.role === 'button' && n.label === '' && Math.round(n.w) === 32 && inside(n, r) && !(arrow && Math.abs(n.x - arrow.x) < 1)).sort((a, b) => a.x - b.x);
  const more = btns[btns.length - 1];
  check(`${tag}: hover buttons`, btns.length >= 3, { buttons: btns.map((b) => Math.round(b.x)), arrow: arrow && Math.round(arrow.x) });
  if (!more) return;
  await click(...center(more));
  const menu = (await sem()).filter((n) => /^(Copy id|Make Book|Status|Description)$/.test(n.label.split('\n')[0]));
  await shot(`${tag}-menu`);
  check(`${tag}: more-actions menu opens`, menu.length > 0, menu.slice(0, 4).map((n) => n.label.split('\n')[0]));
  await page.keyboard.press('Escape'); await settle(500);
}

async function breadcrumb(tag, pane) {
  const { nodes } = await row('…', pane);
  const crumbs = () => nodes.filter((n) => n.role === 'button' && ['Constitutional Law', 'Aggregation'].includes(n.label) && n.x >= pane[0] && n.x < pane[1] && n.y > 140);
  const rest = crumbs().map((n) => [n.label, Math.round(n.x), Math.round(n.w)]);
  const r = (await row('…', pane)).row;
  await move(r.x + 300 > pane[1] ? r.x + 100 : r.x + 300, r.y + r.h / 2);
  const hov = (await sem()).filter((n) => n.role === 'button' && ['Constitutional Law', 'Aggregation'].includes(n.label) && n.x >= pane[0] && n.x < pane[1] && n.y > 140).map((n) => [n.label, Math.round(n.x), Math.round(n.w)]);
  check(`${tag}: crumb geometry unchanged on hover`, JSON.stringify(rest) === JSON.stringify(hov) && rest.length === 2, { rest, hover: hov });
  // Hover the omission marker to reveal omitted crumbs.
  const dots = nodes.find((n) => n.label === '…' && n.x >= pane[0] && n.x < pane[1] && n.y > 140);
  const ellipsis = dots ? center(dots) : rest.length ? [rest[0][1] + rest[0][2] + 30, r.y + r.h / 2] : null;
  cur.ellipsisAt = ellipsis && ellipsis.map(Math.round);
  if (ellipsis) {
    await move(...ellipsis);
    await settle(400);
    await shot(`${tag}-omitted-popover`);
    const pop = (await sem()).filter((n) => n.x < 604 && ['Federal Powers', 'Commerce Clause', 'Substantial Effects'].includes(n.label.split('\n')[0]));
    check(`${tag}: omitted crumbs popover`, pop.length >= 3, pop.map((n) => n.label.split('\n')[0]));
    await move(150, 700);
  }
}

async function open(w, h) {
  const context = await browser.newContext({ viewport: { width: w, height: h } });
  await context.route('**/*', (route) => { const u = route.request().url(); if (u.startsWith(`http://127.0.0.1:${port}/`)) return route.continue(); result.blocked.push(u); return route.abort(); });
  page = await context.newPage();
  page.on('pageerror', (e) => result.errors.push(String(e).split('\n')[0]));
  await page.goto(`http://127.0.0.1:${port}/`, { waitUntil: 'load' });
  await page.waitForFunction(() => window.arrow478Ready === true, null, { timeout: 60000 });
  await settle(1500);
  return context;
}
async function expandOutline(pane) {
  const { nodes, row: r } = await row('Outline', pane);
  const a = r && restingArrow(nodes, r);
  if (a) await click(...center(a));
  await move(150, 700);
  check('setup: Outline expanded', await hasChild('Necessary and Proper Clause after McCulloch v. Maryland', pane));
}

// After a hover the Short row's semantics label is its status chip tooltip.
const SHORT = /^Short\n|^Work on this\.\.\.\nUntil/;
try {
  // A: narrow pane (400px Home pane beside a detail pane) in a 1000px desktop viewport.
  cur = result.scenarios.narrowPane = { viewport: [1000, 800], checks: [], shots: [] };
  let ctx = await open(1000, 800);
  { const { row: r } = await row('Constitutional Law\nTo Do'); if (r) await click(r.x + r.w - 150 > 0 ? 560 : r.x + 300, r.y + r.h / 2); }
  const narrow = [200, 604];
  // The detail pane narrows Home: the Outline row ends at the pane split.
  { const o = (await row('Outline', [200, 604])).row; check('setup: detail pane narrows Home', o && o.x + o.w <= 610, o && [Math.round(o.x), Math.round(o.w)]); }
  await expandOutline(narrow);
  await shot('A-setup');
  await toggle('A1-long-name', 'Necessary and Proper', 'Implied powers', narrow, true);
  await toggle('A1e-long-name-glyph-left', 'Necessary and Proper', 'Implied powers', narrow, true, -3);
  await move(150, 700);
  await breadcrumb('A2-breadcrumb', narrow);
  await toggle('A2-breadcrumb', '…', 'Wickard v. Filburn', narrow, true);
  await toggle('A2e-breadcrumb-glyph-left', '…', 'Wickard v. Filburn', narrow, true, -3);
  await move(150, 700);
  await actionMenu('A3-actions', 'Necessary and Proper', narrow);
  // Medium name: at rest its arrow sits inside the strip the hover actions open over.
  await toggle('A4-medium-name', 'Tenth Amendment', 'Printz v. United States', narrow, true);
  await toggle('A4e-medium-name-glyph-left', 'Tenth Amendment', 'Printz v. United States', narrow, true, -3);
  await move(150, 700);
  await actionMenu('A5-medium-actions', 'Tenth Amendment', narrow);
  await ctx.close();

  // B: narrow viewport (480px) with a mouse: no hover actions by design.
  cur = result.scenarios.narrowViewport = { viewport: [480, 800], checks: [], shots: [] };
  ctx = await open(480, 800);
  await shot('B-setup-0');
  await expandOutline([0, 480]);
  await toggle('B1-long-name', 'Necessary and Proper', 'Implied powers', [0, 480], false);
  await toggle('B1e-long-name-glyph-left', 'Necessary and Proper', 'Implied powers', [0, 480], false, -3);
  await ctx.close();

  // C: wide pane control (Home alone in a 1400px viewport).
  cur = result.scenarios.widePane = { viewport: [1400, 900], checks: [], shots: [] };
  ctx = await open(1400, 900);
  await toggle('C1-short', SHORT, 'First', [200, 1400], true);
  await toggle('C1e-short-glyph-left', SHORT, 'First', [200, 1400], true, -3);
  await move(150, 800);
  await actionMenu('C2-actions', SHORT, [200, 1400]);
  await ctx.close();
} catch (e) {
  result.errors.push('DRIVER: ' + String(e.stack || e));
} finally {
  await browser.close(); server.close(); fs.rmSync(home, { recursive: true, force: true });
}
const failed = Object.values(result.scenarios).flatMap((s) => s.checks.filter((c) => !c.ok).map((c) => c.name));
result.failed = failed;
fs.writeFileSync(path.join(outDir, `${mode}-result.json`), JSON.stringify(result, null, 1));
console.log(JSON.stringify({ mode, failed, errors: result.errors, blocked: result.blocked.length }, null, 1));
const unexpected = result.errors.filter((e) => !e.startsWith('ReferenceError: pdfjsLib is not defined') && e !== 'Error');
if (mode === 'after' && (failed.length || unexpected.length)) process.exit(1);
