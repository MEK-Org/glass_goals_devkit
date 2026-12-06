// #527 hairline capture driver (fork of scripts-520/live.mjs; adds DPR env -> deviceScaleFactor).
// usage: node live.mjs URL OUT_DIR STEPS_JSON
// Steps as drive.mjs plus {op:'type',text} {op:'clicklabel',label,dx?,dy?}
// {op:'sem',name} dumps semantics; {op:'semon'} enables Flutter semantics.
import fs from 'node:fs'; import path from 'node:path'; import os from 'node:os';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const { chromium } = require('/usr/local/lib/node_modules/playwright');
const [url, out, stepsFile] = [process.argv[2], path.resolve(process.argv[3]), process.argv[4]];
fs.mkdirSync(out, { recursive: true });
const steps = JSON.parse(fs.readFileSync(stepsFile, 'utf8'));
const home = fs.mkdtempSync(path.join(process.env.TMPDIR || os.tmpdir(), 'chrome527live-'));
const browser = await chromium.launch({executablePath:'/usr/bin/google-chrome',headless:true,args:['--no-sandbox'],env:{PATH:process.env.PATH,HOME:home,XDG_CONFIG_HOME:home,XDG_CACHE_HOME:home,LANG:'C.UTF-8'}});
const result = { url, steps: [], errors: [], console: [] };
try {
  const context = await browser.newContext({ deviceScaleFactor: +(process.env.DPR||'1'), viewport: { width: +(process.env.VIEWPORT||'1400x900').split('x')[0], height: +(process.env.VIEWPORT||'1400x900').split('x')[1] } });
  const page = await context.newPage();
  page.on('pageerror', e => result.errors.push(e.message));
  page.on('console', m => { if (m.type() === 'error') result.console.push(m.text().slice(0, 300)); });
  await page.goto(url, { waitUntil: 'load', timeout: 120000 });
  await page.waitForSelector('flt-glass-pane, flutter-view', { timeout: 120000 });
  await page.waitForTimeout(6000);
  const sem = () => page.locator('[aria-label], flt-semantics').evaluateAll(es => es.map(e => ({ label: (e.getAttribute('aria-label') || e.textContent || '').trim().slice(0, 60), role: e.getAttribute('role'), rect: (({x,y,width,height}) => ({x:Math.round(x),y:Math.round(y),w:Math.round(width),h:Math.round(height)}))(e.getBoundingClientRect()) })).filter(e => e.label && e.rect.w > 0));
  for (const s of steps) {
    const rec = { ...s };
    if (s.op === 'semon') { const ph = page.locator('flt-semantics-placeholder'); if (await ph.count()) await ph.evaluate(e => e.click()); await page.waitForTimeout(500);
      await page.locator('flt-semantics-host').evaluate(e=>{const st=document.createElement('style');st.textContent='flt-semantics-host, flt-semantics-host * { pointer-events: none !important; }';const r=e.getRootNode();(r.head||r).appendChild(st);}).catch(()=>{}); }
    else if (s.op === 'click') { await page.mouse.move(s.x, s.y, { steps: 6 }); await page.waitForTimeout(150); await page.mouse.down({ button: s.button ?? 'left' }); await page.waitForTimeout(s.hold ?? 100); await page.mouse.up({ button: s.button ?? 'left' }); await page.waitForTimeout(s.after ?? 700); }
    else if (s.op === 'clicklabel') { const all = await sem(); const hit = all.filter(e => e.label === s.label).pop(); rec.hit = hit; if (hit) { const x = hit.rect.x + (s.dx ?? hit.rect.w / 2), y = hit.rect.y + (s.dy ?? hit.rect.h / 2); await page.mouse.move(x, y, { steps: 6 }); await page.waitForTimeout(150); await page.mouse.down(); await page.waitForTimeout(100); await page.mouse.up(); await page.waitForTimeout(s.after ?? 1500); } }
    else if (s.op === 'hoverlabel') { const all = await sem(); const hit = all.filter(e => e.label === s.label).pop(); rec.hit = hit; if (hit) { await page.mouse.move(hit.rect.x + hit.rect.w / 2, hit.rect.y + hit.rect.h / 2, { steps: 6 }); await page.waitForTimeout(s.after ?? 600); } }
    else if (s.op === 'clicklabelin') { const all = await sem(); const hit = all.filter(e => e.label === s.label && e.rect.y >= (s.ymin ?? 0) && e.rect.y <= (s.ymax ?? 1e9) && e.rect.x >= (s.xmin ?? 0)).pop(); rec.hit = hit; if (hit) { await page.mouse.move(hit.rect.x + hit.rect.w / 2, hit.rect.y + hit.rect.h / 2, { steps: 6 }); await page.waitForTimeout(150); await page.mouse.down(); await page.waitForTimeout(100); await page.mouse.up(); await page.waitForTimeout(s.after ?? 1000); } }
    else if (s.op === 'drag') { // held press: down, hold, move in steps, hover (shot), release
      await page.mouse.move(s.x1, s.y1, { steps: 6 }); await page.waitForTimeout(300);
      await page.mouse.down(); await page.waitForTimeout(s.hold ?? 300);
      await page.mouse.move(s.x2, s.y2, { steps: s.steps ?? 20 }); await page.waitForTimeout(s.hover ?? 800);
      if (s.shot) await page.screenshot({ path: path.join(out, `${s.shot}.png`) });
      await page.mouse.up(); await page.waitForTimeout(s.after ?? 1500); }
    else if (s.op === 'dragpath') { // held press from (x1,y1) through waypoints [{x,y,shot?,hover?}], release unless s.cancel (Escape)
      await page.mouse.move(s.x1, s.y1, { steps: 6 }); await page.waitForTimeout(300);
      await page.mouse.down(); await page.waitForTimeout(s.hold ?? 300);
      for (const w of s.path) { await page.mouse.move(w.x, w.y, { steps: w.steps ?? 15 }); await page.waitForTimeout(w.hover ?? 700); if (w.shot) await page.screenshot({ path: path.join(out, `${w.shot}.png`) }); }
      await page.mouse.up(); await page.waitForTimeout(s.after ?? 1500); }
    else if (s.op === 'reload') { await page.reload({ waitUntil: 'load' }); await page.waitForSelector('flt-glass-pane, flutter-view', { timeout: 120000 }); await page.waitForTimeout(s.after ?? 8000); }
    else if (s.op === 'mark') { result.marks = result.marks || []; result.marks.push({ name: s.name, errors: result.errors.length, console: result.console.length }); }
    else if (s.op === 'move') { await page.mouse.move(s.x, s.y, { steps: 6 }); await page.waitForTimeout(500); }
    else if (s.op === 'down') { await page.keyboard.down(s.key); await page.waitForTimeout(150); }
    else if (s.op === 'up') { await page.keyboard.up(s.key); await page.waitForTimeout(300); }
    else if (s.op === 'key') { await page.keyboard.press(s.key); await page.waitForTimeout(s.after ?? 500); }
    else if (s.op === 'type') { await page.keyboard.type(s.text, { delay: 40 }); await page.waitForTimeout(300); }
    else if (s.op === 'wait') await page.waitForTimeout(s.ms);
    else if (s.op === 'shot') await page.screenshot({ path: path.join(out, `${s.name}.png`) });
    else if (s.op === 'sem') fs.writeFileSync(path.join(out, `${s.name}.json`), JSON.stringify(await sem(), null, 1));
    result.steps.push(rec);
  }
} finally {
  fs.writeFileSync(path.join(out, 'result.json'), JSON.stringify(result, null, 1));
  await browser.close(); fs.rmSync(home, { recursive: true, force: true });
}
console.log(JSON.stringify({ steps: result.steps.length, errors: result.errors.slice(0, 5), console: result.console.length }));
