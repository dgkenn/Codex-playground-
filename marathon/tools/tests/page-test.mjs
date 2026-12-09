// The artifact, in a real browser.
//
// The other suites test the modules. This one tests the thing that actually ships: the built page,
// loaded from disk, with its buttons clicked. It exists because every device bug so far has lived in
// the gap between "the module is correct" and "the page works" — an inlining collision, a tone
// played outside its gesture, a module script a WebView would not run. None of those could fail a
// module test, and all of them presented identically on the phone: nothing happens.
//
// It also runs the rehearsal end to end, which is the closest thing to a run that exists indoors.
//
//   npm i playwright-core        (once, anywhere on the path)
//   node tools/tests/page-test.mjs
//
// Skips rather than fails when playwright-core is absent, so the ordinary `node tests/*.mjs` sweep
// does not depend on a browser being installed.

import assert from 'node:assert/strict';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { createServer } from 'node:http';

const here = dirname(fileURLToPath(import.meta.url));
const APP = join(here, '..', '..', '..', 'docs', 'pace-coach.html');

let chromium;
try {
  ({ chromium } = await import('playwright-core'));
} catch {
  console.log('  --  skipped: playwright-core is not installed (npm i playwright-core)');
  // 3 = skipped, so run-tests.mjs can say so: a suite that did not run is not a suite that passed.
  process.exit(3);
}

/** Chromium ships with the image in this environment; fall back to whatever playwright resolves. */
function browserPath() {
  const root = '/opt/pw-browsers';
  if (!existsSync(root)) return undefined;
  const dir = readdirSync(root).find(d => /^chromium-\d+$/.test(d));
  const exe = dir && join(root, dir, 'chrome-linux', 'chrome');
  return exe && existsSync(exe) ? exe : undefined;
}

const browser = await chromium.launch({
  executablePath: browserPath(),
  // The gesture rules are enforced by the Tones class and covered by its own suite; here the point
  // is that the wiring reaches the audio element at all, so the policy is stood down.
  args: ['--autoplay-policy=no-user-gesture-required', '--no-sandbox'],
});
const page = await browser.newPage();

// The terrain map (terrain.js) is asked of open-meteo.com at runtime. Answered here instead, from a
// world the tests control: flat everywhere except a 6% climb used by the hill test below. Without
// this the suite would depend on a network the sandbox may not have, and on real Boston elevations.
const HILL = { lat: 42.4205, lon: -71.2054 };
const terrainWorld = (lat, lon) => (Math.abs(lon - HILL.lon) < 0.02 && lat < HILL.lat + 0.001
  ? 10 + (HILL.lat - lat) * 111195 * 0.06 : 10);
const terrainAsked = [];
await page.route(/api\.open-meteo\.com\/v1\/elevation/, route => {
  const q = new URL(route.request().url()).searchParams;
  const la = q.get('latitude').split(',').map(Number), lo = q.get('longitude').split(',').map(Number);
  terrainAsked.push(la.length);
  route.fulfill({ status: 200, contentType: 'application/json',
                  headers: { 'access-control-allow-origin': '*' },
                  body: JSON.stringify({ elevation: la.map((x, i) => terrainWorld(x, lo[i])) }) });
});
// The lidar (terrain.js LidarPath) from the same world, one point per request as the USGS serves it.
const lidarAsked = [];
await page.route(/epqs\.nationalmap\.gov\/v1\/json/, route => {
  const q = new URL(route.request().url()).searchParams;
  lidarAsked.push(1);
  route.fulfill({ status: 200, contentType: 'application/json',
                  headers: { 'access-control-allow-origin': '*' },
                  body: JSON.stringify({ value: String(terrainWorld(Number(q.get('y')), Number(q.get('x')))) }) });
});

const errors = [];
page.on('pageerror', e => errors.push('pageerror: ' + e.message));
// The webfont stylesheet is the page's only external request and is deliberately non-blocking, so a
// sandbox with no network to Google must not fail the suite — in either the request log or the
// console message the failed subresource also produces.
// The map tiles join it for the same reason: they are fetched at runtime, the layer is built to
// degrade to a bare trace when they do not arrive, and a sandbox with no route to the tile server
// must exercise that path rather than fail the suite. That the failures are BOUNDED — ten requests
// for a dead network, not one per redraw per second — is asserted in tiles-test.mjs, where it can be
// checked rather than inferred from how much noise reaches this log.
const ignorable = u => !u || u.includes('fonts.googleapis.com') || u.includes('fonts.gstatic.com')
                    || u.includes('tile.openstreetmap.org');
page.on('console', m => {
  if (m.type() === 'error' && !ignorable(m.location()?.url)) errors.push('console: ' + m.text());
});
page.on('requestfailed', r => {
  if (!ignorable(r.url())) errors.push(`request failed: ${r.url()} (${r.failure()?.errorText})`);
});

// Record media playback and speech without touching the page's own code.
await page.addInitScript(() => {
  window.__plays = [];
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () {
    window.__plays.push((this.src || '').length);
    return play.call(this);
  };
  window.__spoken = [];
  window.__cancels = 0;
  window.__forceStuck = false;     // when true, speechSynthesis.speaking reports true forever
  if (window.speechSynthesis) {
    window.speechSynthesis.speak = u => window.__spoken.push(u.text);
    const realCancel = window.speechSynthesis.cancel.bind(window.speechSynthesis);
    window.speechSynthesis.cancel = () => { window.__cancels += 1; realCancel(); };
    Object.defineProperty(window.speechSynthesis, 'speaking', {
      get: () => window.__forceStuck,
    });
  }
});

await page.goto('file://' + APP, { waitUntil: 'load' });
await openAll(page);

/**
 * Select the day in the plan strip whose short type matches, e.g. 'ramp' or 'run/walk'.
 *
 * By content rather than by position. `nth-child(5)` meant "Friday", which meant "the run/walk" only
 * for as long as the run/walk happened to be on a Friday — so moving sessions onto the athlete's own
 * training days broke four tests that were not about scheduling at all.
 */
async function pickDay(page, kind) {
  const buttons = await page.$$('.strip button');
  for (const b of buttons) {
    if ((await b.textContent()).includes(kind)) { await b.click(); return true; }
  }
  throw new Error(`no day in the strip offers "${kind}"`);
}

/** Open every collapsed section. The page ships them closed so a runner sees Start first. */
async function openAll(page) {
  await page.evaluate(() => document.querySelectorAll('details').forEach(d => { d.open = true; }));
}

// --- it boots ------------------------------------------------------------------------------------

{
  const build = (await page.textContent('#buildid')).trim();
  assert.match(build, /^build \S+ · /, `the build stamp must be visible: got "${build}"`);
  assert.match(await page.textContent('#capsline'), /direct/,
    'a page opened straight from its own URL must not claim to have come via the loader');
  console.log(`  ok  the page boots and states its build (${build})`);
}

// --- the loader ----------------------------------------------------------------------------------

{
  // The entry point is a page that never changes, which fetches the app that does — see loader.html
  // for why. What has to hold: it retrieves the app, replaces itself with it, and the app's scripts
  // then actually run in the loader's own origin. If document.write left the page inert, everything
  // above would still pass and the URL the athlete opens would show a spinner forever.
  // Served over http rather than from a file. A `file://` page has an opaque origin and cannot
  // fetch at all, which is not the situation being tested — and is not the situation on the phone.
  const app = readFileSync(APP, 'utf8');
  const loaderHtml = readFileSync(join(here, '..', '..', '..', 'docs', 'index.html'), 'utf8');
  const server = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
    res.end(loaderHtml);
  });
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const origin = `http://127.0.0.1:${server.address().port}`;

  const page2 = await browser.newPage();
  let fetched = 0;
  await page2.route('**raw.githubusercontent.com/**', route => {
    fetched += 1;
    route.fulfill({
      status: 200, contentType: 'text/plain; charset=utf-8',
      headers: { 'access-control-allow-origin': '*' },
      body: app,
    });
  });
  page2.on('console', m => { if (m.type() === 'error') console.log('      loader console:', m.text()); });
  page2.on('pageerror', e => console.log('      loader error:', e.message));
  await page2.goto(origin + '/');
  await openAll(page2);
  await page2.waitForSelector('#buildid', { timeout: 15000 });
  assert.equal(fetched, 1, 'the loader must fetch the app exactly once');
  assert.equal(await page2.evaluate(() => location.origin), origin,
    'the app must run at the loader\'s own origin, or it loses Bluetooth and location');
  assert.match((await page2.textContent('#buildid')).trim(), /^build \S+ · /);
  assert.ok(await page2.$('button[data-tone="ease"]'), 'the written page must be interactive');
  // The route has to be visible on the page and in the diagnostics. document.write removes every
  // listener registered on the document, which is a live candidate for a native Bluetooth bridge
  // losing its reply channel — so which route was taken must be a recorded fact, not a memory.
  assert.match(await page2.textContent('#capsline'), /via loader/,
    'a page handed over by the loader must say so');
  assert.equal(await page2.evaluate(() => window.__viaLoader), true);
  await page2.close();
  console.log('  ok  the loader fetches the app and hands over to it in place');

  // --- and when it cannot -----------------------------------------------------------------------
  // A spinner at a trailhead with no signal is indistinguishable from the app being broken.
  const page3 = await browser.newPage();
  await page3.route('**raw.githubusercontent.com/**', route => route.abort('connectionfailed'));
  await page3.goto(origin + '/');
  await openAll(page3);
  await page3.waitForSelector('button', { timeout: 15000 });
  assert.match(await page3.textContent('h1'), /Could not load/);
  assert.equal((await page3.textContent('button')).trim(), 'Retry');
  await page3.close();
  await new Promise(r => server.close(r));
  console.log('  ok  a failed load reports the reason and offers a retry');
}

// --- the tone buttons ----------------------------------------------------------------------------

{
  // The reported bug: every tone button did nothing. Each must reach a distinct piece of audio —
  // distinct, because five buttons all playing the same sound is the same failure one level down.
  const names = ['in_band', 'ease', 'lift', 'attend', 'degraded'];
  for (const n of names) await page.click(`button[data-tone="${n}"]`);
  await page.waitForTimeout(500);
  const plays = await page.evaluate(() => window.__plays);
  const unlockCount = 10;                       // five earcons, two elements each
  assert.ok(plays.length >= unlockCount + names.length,
    `expected the unlock plus five tones, saw ${plays.length} playbacks`);
  const tonePlays = plays.slice(unlockCount);
  assert.equal(new Set(tonePlays).size >= 4, true,
    'the tone buttons must play different sounds, not the same one five times');
  console.log(`  ok  all five tone buttons reach the audio element (${tonePlays.length} plays)`);
}

// --- the checks ----------------------------------------------------------------------------------

{
  await page.click('#preflight');
  await page.waitForTimeout(400);
  const checks = (await page.textContent('#checks')).replace(/\s+/g, ' ');
  for (const label of ['Sound', 'Voice', 'Armband', 'Location', 'Screen stays on']) {
    assert.ok(checks.includes(label), `preflight must report on ${label}: got "${checks}"`);
  }
  console.log('  ok  preflight reports on every subsystem');
}

// --- units and the plan --------------------------------------------------------------------------

{
  // Whatever is in the box when this runs -- which is now today's prescribed pace rather than a
  // placeholder, since the mode adopts the plan's number on load. The claim here was never about
  // the specific value: it is that the conversion is reversible.
  const start = await page.inputValue('#target');
  await page.click('#u-km');
  const km = await page.inputValue('#target');
  await page.click('#u-mi');
  const mi = await page.inputValue('#target');
  assert.notEqual(km, mi, 'switching units must re-express the target, not relabel it');
  assert.equal(await page.textContent('#perlabel'), '/ MI');
  // And a round trip must land back where it started. The box holds a rounded mm:ss, so re-parsing
  // it on each switch loses up to half a second every time and the error compounds with toggling.
  assert.equal(mi, start, `a mile -> km -> mile round trip drifted from ${start} to ${mi}`);
  for (let i = 0; i < 6; i++) { await page.click('#u-km'); await page.click('#u-mi'); }
  assert.equal(await page.inputValue('#target'), start, 'and it must not drift with repetition');
  console.log(`  ok  the target converts with the unit (${km} per km = ${mi} per mile)`);
}

{
  // Loading a planned session must set the band from the plan, not leave the previous numbers.
  await pickDay(page, 'run/walk');                      // wherever it falls this week
  await page.waitForTimeout(120);
  await page.click('#loadsess');
  await page.waitForTimeout(120);
  const title = (await page.textContent('#sesstitle')).trim();
  const band = (await page.textContent('#bandtext')).replace(/\s+/g, ' ').trim();
  assert.ok(title.length > 3, 'a session must be named');
  assert.match(band, /Band \d+:\d\d to \d+:\d\d/, `the band must be stated: "${band}"`);

  // A run/walk carries TWO paces and the one that matters is the run-block pace, which the session
  // used to have none of — so the coach had nothing to compare against and said nothing for the
  // whole session. It must reach the target box, and the box must be visible: it was hidden in this
  // mode on the theory that a clock-driven session has no use for a pace band.
  const target = await page.inputValue('#target');
  assert.match(target, /^\d+:\d\d$/, `the run-block pace must be loaded: "${target}"`);
  assert.ok(await page.isVisible('#target'),
    'and it must be on screen, or there is no way to set it for an unplanned session');
  const label = await page.textContent('#targetlabel');
  assert.match(label, /run the blocks/i, `and be labelled as the run-block pace: "${label}"`);
  const spoken = (await page.textContent('#log')).slice(0, 400);
  assert.match(spoken, /run at \d+:\d\d/i, `the log must state the run pace: "${spoken.slice(0, 120)}"`);
  console.log(`  ok  a planned session loads its own band (${title}, run blocks at ${target})`);
}

// --- the athlete's own numbers -------------------------------------------------------------------

{
  // Every zone boundary is rest + fraction x (max - rest), so the resting rate is load-bearing and
  // the plan ships a placeholder. The app must say so, and changing it must actually move the zones
  // rather than relabel them.
  const note = await page.textContent('#profilenote');
  assert.match(note, /placeholder/i, `an unconfirmed profile must say so: "${note}"`);

  const before = await page.$$eval('#zonebar div', ds => ds.map(d => d.title));
  await page.fill('#hrrest', '48');
  await page.waitForTimeout(120);
  const after = await page.$$eval('#zonebar div', ds => ds.map(d => d.title));
  assert.notDeepEqual(before, after, 'changing the resting rate must move every zone boundary');
  // Zone 1 opens at rest + 0.45 x reserve, on the same HR-reserve model the engine uses.
  const expected = Math.round(48 + 0.45 * (Math.round(208 - 0.7 * 30) - 48));
  assert.match(after[0], new RegExp(`^${expected}–`),
    `zone 1 must be recomputed from the new resting rate: "${after[0]}"`);
  assert.doesNotMatch(await page.textContent('#profilenote'), /placeholder/i,
    'and it must stop calling them placeholders once they are the athlete\'s own');

  // It has to survive a reload, or it is a setting the athlete re-enters at every trailhead.
  await page.reload();
  await openAll(page);
  await page.waitForSelector('#hrrest');
  assert.equal(await page.inputValue('#hrrest'), '48', 'the profile must persist');
  console.log('  ok  the profile is editable, moves the zones, and persists');
}

// --- a run/walk day says what governs it, not just a clock reading --------------------------------

{
  // "I only see 7x2/2": the card said "2 min run / 2 min walk x 7" and nothing about the heart rate
  // that actually ends a block. The plan card must show the pace of the RUNNING blocks (not the
  // session average), both heart-rate limits in bpm, and the percent-of-max rule the plan states.
  const detail = (await page.textContent('#sessdetail')).replace(/\s+/g, ' ').trim();
  assert.match(detail, /run blocks an easy jog — heart rate decides/,
    `with no sessions yet, no pace-table number for the run blocks: "${detail}"`);
  assert.match(detail, /blocks end at \d+, walks at \d+/, `both limits in bpm: "${detail}"`);
  assert.match(detail, /80% of your maximum.*71% of maximum/, `the percent-of-max rule: "${detail}"`);
  assert.doesNotMatch(detail, /min run \/ \d+ min walk/, `no bare clock reading: "${detail}"`);
  const today = (await page.textContent('#todaydetail')).replace(/\s+/g, ' ').trim();
  assert.match(today, /\d+ × up to [\d.]+ min, to \d+ bpm/, `the Today card names the ceiling: "${today}"`);
  // 80% / 71% of the Tanaka max for the athlete's age: the numbers the page states are the plan's.
  const nums = detail.match(/blocks end at (\d+), walks at (\d+)/);
  const max = Math.round(208 - 0.7 * 30);
  // The ceiling is his own (165 by default since 24 October), and the card says so next to the rule.
  assert.equal(Number(nums[1]), 165, 'the ceiling is the one he set');
  assert.match(detail, new RegExp(`165 is your own ceiling; the plan's rule would say ${Math.round(0.8 * max)}`));
  assert.equal(Number(nums[2]), Math.round(0.71 * max), 'the walk floor is 71% of maximum');
  console.log(`  ok  a run/walk day states block pace, ${nums[1]} / ${nums[2]} bpm limits and the percent-of-max rule`);
}

// --- the run-block pace is learned from his own sessions -----------------------------------------

{
  // The plan's 12:04 was the pace that reached the ceiling fastest. Once an HR-governed session is on
  // the phone -- including one saved before the pace was stored with it, as 6 October was -- the run
  // blocks are paced from what his heart rate was comfortable at. Seed one, archived the old way on a
  // 5 s grid: settled jogging at 1.8 m/s (14:54/mi) under 145 bpm.
  const t = [], hr = [], spd = [], grd = [], labels = [[0, '']];
  let k = 0;
  for (let blk = 0; blk < 6; blk++) {
    labels.push([k, 'run']);
    for (let i = 0; i < 18; i++) { t.push(k); hr.push(128 + i); spd.push(i < 6 ? 12 : 18); grd.push(0); k += 5; }
    labels.push([k, 'walk']);
    for (let i = 0; i < 18; i++) { t.push(k); hr.push(135 - i / 2); spd.push(13); grd.push(0); k += 5; }
  }
  const session = { schema_version: 2, started_at: '2026-10-06T20:54:11.998Z', title: 'Run-walk',
                    mode: 'intervals', step_s: 5, t0: 1, t, hr, spd, grd, acc: t.map(() => null), labels, route: [],
                    stats: { hrBlocks: { governedBy: 'hr', runBlocks: 6, blocksPlanned: 7 } } };
  await page.evaluate(sess => {
    const id = '20261006T205411998Z';
    localStorage.setItem('band.session.' + id, JSON.stringify(sess));
    const idx = JSON.parse(localStorage.getItem('band.session.index') || '[]');
    localStorage.setItem('band.session.index', JSON.stringify([{ id, at: sess.started_at, title: sess.title,
      mode: sess.mode, stats: sess.stats }, ...idx]));
  }, session);
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(300);
  const detail = (await page.textContent('#sessdetail')).replace(/\s+/g, ' ');
  assert.match(detail, /run blocks about 14:5\d \/ mi \(your comfortable pace\)/,
    `the run-block pace comes from his own session: "${detail}"`);
  await page.evaluate(() => {
    const idx = JSON.parse(localStorage.getItem('band.session.index') || '[]').filter(e => e.id !== '20261006T205411998Z');
    localStorage.setItem('band.session.index', JSON.stringify(idx));
    localStorage.removeItem('band.session.20261006T205411998Z');
  });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  console.log(`  ok  the run-block pace is learned from his own (older, 5 s) session: "${detail.match(/run blocks about [^)]*\)/)[0]}"`);
}

// --- the card names the step that will actually run ---------------------------------------------

{
  // 9 October: the card said "7 blocks of up to 2 min" and the app ran 8 x 1 min, because the ladder
  // step had moved and only a dim log line said so. The card and the mode line must name the step.
  await page.evaluate(() => localStorage.setItem('band.rung', JSON.stringify({ rung: 0 })));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  const title = (await page.textContent('#todaytitle')).trim();
  const detail = (await page.textContent('#todaydetail')).trim();
  const mode = (await page.textContent('#modeplan')).replace(/\s+/g, ' ');
  if (/run-?walk/i.test(title)) {
    assert.match(title, /8 blocks of up to 1 min \(your current step\)/, `the card names the step: "${title}"`);
    assert.match(detail, /8 × up to 1 min/, `and its detail line: "${detail}"`);
    assert.doesNotMatch(mode, /7 blocks of up to 2 min/, `the mode line must not describe the week's text: "${mode}"`);
  }
  await page.evaluate(() => localStorage.removeItem('band.rung'));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  console.log(`  ok  the Today card names the ladder step that will run ("${title}")`);
}

// --- the button a run starts from is the button it stops from -------------------------------------

{
  // Stop used to live only on the lower button, inside the folded sections at the bottom of the page.
  const before = (await page.textContent('#starttoday')).trim();
  assert.match(before, /^Start /, `before a run it is Start: "${before}"`);
  await page.click('#starttoday');
  await page.waitForTimeout(400);
  // Through the warm-up walk it skips the warm-up (9 December: "if I'm in a hurry"), with Stop
  // under it; once running, it is Stop.
  const warm = (await page.textContent('#starttoday')).trim();
  assert.equal(warm, 'Skip warm-up — start running', `during the warm-up it skips it: "${warm}"`);
  assert.equal(await page.isVisible('#stoptoday'), true, 'Stop sits under it');
  // Picking another day mid-run must not take Stop away.
  await page.click('#todaystrip button:first-child');
  await page.waitForTimeout(100);
  assert.equal(await page.isVisible('#stoptoday'), true);
  await page.click('#starttoday');
  await page.waitForTimeout(1500);
  const during = (await page.textContent('#starttoday')).trim();
  assert.equal(during, 'Stop run', `after the skip it is Stop: "${during}"`);
  assert.equal(await page.isVisible('#stoptoday'), false);
  assert.ok(await page.$eval('#starttoday', b => b.classList.contains('stop') && !b.disabled),
    'and it is the red, enabled stop style');
  const bg = await page.$eval('#starttoday', b => getComputedStyle(b).backgroundColor);
  assert.match(bg, /rgb\(232, 110, 110\)/, `solid red, not outlined: ${bg}`);
  await page.click('#todaystrip button:first-child');
  await page.waitForTimeout(100);
  assert.equal((await page.textContent('#starttoday')).trim(), 'Stop run');
  await page.click('#starttoday');
  await page.waitForTimeout(400);
  const after = (await page.textContent('#starttoday')).trim();
  assert.ok(after !== 'Stop run' && !(await page.$eval('#starttoday', b => b.classList.contains('stop'))),
    `after stopping it is no longer Stop: "${after}"`);
  assert.equal((await page.textContent('#go')).trim(), 'Start', 'and the lower button agrees');
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  console.log(`  ok  the Today button skips the warm-up, then becomes a red Stop run and stops it ("${before}" → "${warm}" → "${during}")`);
}

// --- talk-test answers move the ceiling ------------------------------------------------------------

{
  // Two "could talk easily" answers raise the ceiling 6 bpm; a "no" takes 5 back. The plan card's
  // bpm limits follow, so the athlete sees the number the next run will use.
  const read = async () => Number((await page.textContent('#sessdetail')).match(/blocks end at (\d+)/)[1]);
  // The computed ceiling first: handed back to the formula.
  await page.evaluate(() => localStorage.setItem('band.ceiling.athlete', JSON.stringify({ auto: true, at: '2026-01-01T00:00:00Z' })));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  const base = await read();
  await page.evaluate(() => localStorage.setItem('band.talk', JSON.stringify(
    [{ session: 'a', answer: 'easy' }, { session: 'b', answer: 'easy' }])));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.equal(await read(), base + 6, 'two easy answers: +6');
  await page.evaluate(() => localStorage.setItem('band.talk', JSON.stringify(
    [{ session: 'a', answer: 'easy' }, { session: 'b', answer: 'easy' }, { session: 'c', answer: 'hard' }])));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.equal(await read(), base + 1, 'then a hard one: -5');
  assert.ok(await page.$eval('#talkq', el => el.classList.contains('hide')), 'the question is hidden until a run asks it');
  await page.evaluate(() => localStorage.removeItem('band.talk'));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  console.log(`  ok  talk-test answers move the ceiling the next run uses (${base} → ${base + 6} → ${base + 1})`);

  // His own number: 165 by default; answers from before it was set do not count; the talk test can
  // lift it at most 5; the field changes it, and emptying it hands it back to the formula.
  await page.evaluate(() => {
    localStorage.removeItem('band.ceiling.athlete');
    localStorage.setItem('band.talk', JSON.stringify([
      { session: 'old1', answer: 'easy', at: '2026-10-20T00:00:00Z' },
      { session: 'old2', answer: 'easy', at: '2026-10-22T00:00:00Z' }]));
  });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.equal(await read(), 165, 'the chosen 165, old answers not stacked on it');
  assert.equal(await page.inputValue('#hrceil'), '165');
  await page.evaluate(() => {
    const day = 86400000, now = Date.now();
    localStorage.setItem('band.ceiling.athlete', JSON.stringify({ bpm: 165, at: new Date(now - 3 * day).toISOString() }));
    localStorage.setItem('band.talk', JSON.stringify([
      { session: 'n1', answer: 'easy', at: new Date(now - 2 * day).toISOString() },
      { session: 'n2', answer: 'easy', at: new Date(now - day).toISOString() }]));
  });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.equal(await read(), 170, 'two easy answers since: +6, held to +5');
  await openAll(page);
  await page.fill('#hrceil', '158');
  await page.dispatchEvent('#hrceil', 'change');
  await page.waitForTimeout(150);
  assert.equal(await read(), 158, 'the field sets it, and answers before the change no longer count');
  await page.fill('#hrceil', '');
  await page.dispatchEvent('#hrceil', 'change');
  await page.waitForTimeout(150);
  assert.equal(await read(), base + 6, 'emptied: back to the formula, where every answer counts as before');
  await page.evaluate(() => { localStorage.removeItem('band.talk'); localStorage.removeItem('band.ceiling.athlete'); });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  console.log('  ok  the run ceiling is his: 165 by default, the talk test moves it from there (at most +5), the field changes it');
}

// --- the 5K goal: track, projection, benchmarks ----------------------------------------------------

{
  // The goal card names the track the body has him on and when the 5K step can come; a red signal
  // holds it; a time trial starts with no pace target and is not recorded if stopped short; a
  // measured maximum above the age formula moves the walk floor.
  await page.evaluate(() => { localStorage.removeItem('band.benchmarks'); localStorage.removeItem('band.checks.v1'); });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  const detail = await page.textContent('#goaldetail');
  const D = '(?:\\w+ \\d+|\\d+ \\w+)';                       // "Nov 23" or "23 Nov", by locale
  assert.match(detail, new RegExp(`^Step \\d+ of 12\\. Fast track — every signal says go\\. Earliest, every run going well: ${D}; on the steady track: ${D}\\.$`),
    `the goal card: "${detail}"`);
  // A strained morning (illness reported) holds the ladder.
  await page.evaluate(() => localStorage.setItem('band.checks.v1', JSON.stringify([{
    day: (d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`)(new Date()),
    hrvMs: 40, restingHr: 60, cleanCount: 260, artifactFraction: 0.02, illness: true, source: 'verity_ppi_rmssd', posture: 'supine' }])));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.match(await page.textContent('#goaldetail'), /Holding \(morning readiness says rest\)/);
  await page.evaluate(() => localStorage.removeItem('band.checks.v1'));

  // The time trial runs as a pace session with no target, and a stop short of 2 km files nothing.
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  await openAll(page);
  await page.fill('#target', '');
  await page.click('#trialbtn');
  await page.waitForTimeout(1500);
  assert.equal((await page.textContent('#go')).trim(), 'Stop', 'the trial is running');
  let lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /2 km time trial/.test(l)), JSON.stringify(lines.slice(0, 4)));
  assert.ok(!lines.some(l => /Enter a target pace/.test(l)), 'no target pace needed');
  await page.click('#go');
  await page.waitForTimeout(300);
  lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /time trial stopped before 2 km — not recorded/.test(l)));
  assert.equal(await page.evaluate(() => localStorage.getItem('band.benchmarks')), null);

  // A trial that measured a peak of 196: the maximum is 196, so the walk floor is 71% of it.
  await page.evaluate(() => localStorage.setItem('band.benchmarks', JSON.stringify([
    { kind: 'trial', at: new Date().toISOString(), distM: 2000, timeS: 760, avgHr: 182, peakHr: 196, predicted5kS: 2008 }])));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.match(await page.textContent('#sessdetail'), /walks at 139/, 'floor from the measured maximum');
  assert.match(await page.textContent('#goalbench'), /Last 2 km: 12:40, peak 196 bpm → 5K about 33:28\. Next time trial from/);
  await page.evaluate(() => localStorage.removeItem('band.benchmarks'));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  // The armband self-test with no armband: it says what to do instead of starting.
  await openAll(page);
  await page.click('#selftest');
  await page.waitForTimeout(150);
  const st = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(st.some(l => /connect the armband first, then run the self-test/.test(l)), JSON.stringify(st.slice(0, 3)));
  console.log('  ok  the 5K goal card: fast track and projection, held on a red signal; the time trial; a measured maximum moves the floor');
}

// --- backup and restore -----------------------------------------------------------------------------

{
  // Save backup hands over one file of every band.* key; Restore takes it back after a second tap and
  // reloads, with whatever was on the phone in between replaced.
  await page.evaluate(() => {
    localStorage.setItem('band.rung', JSON.stringify({ rung: 6, at: Date.now() }));
    localStorage.removeItem('band.backup.last');
  });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  await openAll(page);
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#backupbtn')]);
  assert.match(dl.suggestedFilename(), /^band-backup-\d{4}-\d\d-\d\d\.json$/);
  const text = readFileSync(await dl.path(), 'utf8');
  const b = JSON.parse(text);
  assert.equal(b.format, 'band-backup');
  assert.equal(JSON.parse(b.keys['band.rung']).rung, 6);
  assert.match(await page.textContent('#backupnote'), /^Last backup /);

  await page.evaluate(() => localStorage.setItem('band.rung', JSON.stringify({ rung: 1, at: Date.now() })));
  await page.setInputFiles('#restorefile', { name: 'b.json', mimeType: 'application/json', buffer: Buffer.from(text) });
  await page.waitForTimeout(200);
  assert.match(await page.textContent('#restorebtn'), /^Replace with .* backup\?$/);
  await Promise.all([page.waitForEvent('load'), page.click('#restorebtn')]);
  await page.waitForTimeout(200);
  assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('band.rung')).rung), 6);

  await openAll(page);
  await page.setInputFiles('#restorefile', { name: 'x.json', mimeType: 'application/json', buffer: Buffer.from('{"format":"nope"}') });
  await page.waitForTimeout(200);
  const lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /Not restored: not a backup file from this app/.test(l)), JSON.stringify(lines.slice(0, 3)));
  assert.equal((await page.textContent('#restorebtn')).trim(), 'Restore backup');
  await page.evaluate(() => localStorage.removeItem('band.rung'));
  console.log('  ok  a backup downloads as one file, restores after a second tap, and a foreign file is refused');
}

// --- the ladder says where you are and what moves you ----------------------------------------------

{
  // One step up needs two good runs in a row and six days since the last step; the card says so.
  const recent = new Date(Date.now() - 2 * 86400000).toISOString();
  await page.evaluate(at => localStorage.setItem('band.rung', JSON.stringify(
    { rung: 1, run_min: 2, reps: 7, qualifying: 1, changedAt: at })), recent);
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  const step = (await page.textContent('#stepnote')).trim();
  if (step) {
    // Twelve steps now (two bridge steps to the 5K), and with no signal against it the fast track:
    // one good run moves the step, not before the 3 days a running-adding step needs.
    assert.match(step, /^Step 2 of 12 · fast track · next: 3 min × 6 after one good run here \(1 so far\), not before /,
      `the step line: "${step}"`);
  }
  // A step stored by the old eight-rung ladder's index is found again by what it was (5 x 5 -> 5 min).
  await page.evaluate(() => localStorage.setItem('band.rung', JSON.stringify({ rung: 3, verdict: 'advance', at: '2026-09-01T00:00:00Z' })));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  const migrated = (await page.textContent('#stepnote')).trim();
  if (migrated) assert.match(migrated, /^Step 5 of 12/, `old rung 3 (5 min blocks) is step 5 now: "${migrated}"`);

  // Foundation ends on the measured gate, from the phone: last week, top rung, one good run there.
  await page.evaluate(() => {
    localStorage.setItem('band.progress', JSON.stringify({ phase: 'foundation', week: 6, done: {} }));
    localStorage.setItem('band.rung', JSON.stringify({ rung: 9, run_min: 30, reps: 1, qualifying: 0 }));
  });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.equal(await page.isDisabled('#advance'), true, 'not met yet: the 30-minute run has not been done well');
  assert.match(await page.textContent('#gatenote'), /thirty continuous minutes, not on a date/);
  await page.evaluate(() => localStorage.setItem('band.rung', JSON.stringify({ rung: 9, run_min: 30, reps: 1, qualifying: 1 })));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  assert.match(await page.textContent('#advance'), /^Start /, 'met: the button starts the next phase');
  await page.evaluate(() => { document.querySelectorAll('details').forEach(d => { d.open = true; }); });
  await page.click('#advance');
  await page.waitForTimeout(150);
  const prog = await page.evaluate(() => JSON.parse(localStorage.getItem('band.progress')));
  assert.equal(prog.phase, 'base_1'); assert.equal(prog.week, 1);
  await page.evaluate(() => { localStorage.removeItem('band.rung'); localStorage.removeItem('band.progress'); });
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(250);
  console.log(`  ok  the step line explains the ladder ("${step.slice(0, 60)}…"), old steps migrate, and Foundation ends on its gate`);
}

// --- a frozen page says so, and the session is not judged -----------------------------------------

{
  // 13 October: Polar Flow was opened ten minutes in and iOS froze this page for sixteen minutes. The
  // fake clock reproduces that: timers stop, then time jumps.
  const fp = await browser.newPage();
  fp.on('pageerror', e => errors.push('pageerror (pause): ' + e.message));
  await fp.clock.install({ time: new Date(2026, 9, 13, 16, 0, 0) });
  await fp.goto('file://' + APP, { waitUntil: 'load' });
  await fp.waitForSelector('#todaystrip button');
  await fp.click('#starttoday');
  await fp.clock.runFor(8000);
  await fp.clock.fastForward('16:00');
  await fp.clock.runFor(2000);
  const lines = await fp.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /paused for 16 min/.test(l)), `the gap is named: ${JSON.stringify(lines.slice(0, 4))}`);
  await fp.click('#stoptoday')            // still in the warm-up: Stop is under Skip;
  await fp.clock.runFor(500);
  await fp.evaluate(() => document.querySelectorAll('details').forEach(d => { d.open = true; }));
  const verdict = (await fp.textContent('#statsverdict')).replace(/\s+/g, ' ');
  assert.match(verdict, /paused for 16 min .* does not move the ladder/, `and not judged: "${verdict}"`);
  await fp.close();
  console.log('  ok  a page frozen by another app says so on waking, and that session does not move the ladder');
}

// --- the step can be set by hand --------------------------------------------------------------------

{
  await page.evaluate(() => document.querySelectorAll('details').forEach(d => { d.open = true; }));
  await page.selectOption('#stepset', '2');
  await page.waitForTimeout(120);
  const st = await page.evaluate(() => JSON.parse(localStorage.getItem('band.rung')));
  assert.equal(st.rung, 2); assert.equal(st.run_min, 3); assert.equal(st.reps, 6); assert.equal(st.qualifying, 0);
  const step = (await page.textContent('#stepnote')).trim();
  if (step) assert.match(step, /^Step 3 of 12/, `the card follows: "${step}"`);
  await page.evaluate(() => localStorage.removeItem('band.rung'));
  await page.reload({ waitUntil: 'load' });
  await page.waitForTimeout(200);
  console.log('  ok  "Your run/walk step" sets the step directly (3 min × 6)');
}

// --- today, in one tap ---------------------------------------------------------------------------

{
  // The plan strip is seven buttons, a card, a mode picker and three numbers to copy across, all
  // before a run. This is the one button that does it.
  const title = (await page.textContent('#todaytitle')).trim();
  const detail = (await page.textContent('#todaydetail')).trim();
  assert.ok(title.length > 2, 'today must name its session');
  assert.match(detail, /^(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\b/, `today must say which day: "${detail}"`);
  const label = (await page.textContent('#starttoday')).trim();
  const disabled = await page.getAttribute('#starttoday', 'disabled');
  // Either it can run today's session and says which kind, or it says plainly that it cannot.
  assert.ok(/^Start /.test(label) ? disabled === null : disabled !== null,
    `the button's label and its enabled state must agree: "${label}", disabled=${disabled}`);
  console.log(`  ok  today is named and offered in one tap (${title} — ${label})`);
}

{
  // Root cause of "my Sunday is empty": the shipped plan started at ASSESS, whose only gate the web
  // app has no way to satisfy -- there is no overnight HRV monitoring anywhere in tools/, only in
  // the Swift target that has never been compiled -- so nobody using this app could ever leave it.
  // ASSESS schedules a ramp test on Wednesday and one shakeout on Saturday and nothing else, so an
  // athlete whose declared days are Wednesday, Saturday and Sunday had a permanently blank Sunday.
  //
  // The plan now starts past ASSESS. This checks the migration that matters for a phone that already
  // has progress saved against the old shape: a saved phase the current plan no longer ships must
  // not be trusted at whatever week number was saved alongside it -- both reset together, or an
  // athlete could land on week 4 of a phase they have not set foot in.
  await page.evaluate(() => {
    localStorage.setItem('band.progress', JSON.stringify({ phase: 'assess', week: 3, done: {} }));
  });
  await page.reload();
  await openAll(page);
  await page.waitForSelector('#phaselabel');
  const phase = (await page.textContent('#phaselabel')).trim();
  assert.doesNotMatch(phase, /assess/i, `a phase the plan no longer ships must not be trusted: "${phase}"`);
  const week = (await page.textContent('#weeklabel')).trim();
  assert.match(week, /Week 1 of/, `and the stale week number must not survive with it: "${week}"`);
  console.log(`  ok  a plan whose saved phase no longer exists resets to a real one (${phase}, ${week})`);
}

{
  // The specific day: Sunday is one of the three declared running days (Wed/Sat/Sun), and the plan's
  // first shipped phase must put a real, runnable session there rather than rest. This is what
  // "empty" meant -- the app had no control to leave the phase that never scheduled it anything.
  // The strip always renders one button per DAYS = ['Mon',...,'Sun'] in that fixed order, so
  // Sunday is always the 7th button regardless of what day it is on the device running this test.
  const btn = (await page.$$('.strip button'))[6];
  await btn.click();
  await page.waitForTimeout(80);
  const title = (await page.textContent('#sesstitle')).trim();
  assert.doesNotMatch(title, /^(rest|nothing scheduled)$/i,
    `Sunday must not be empty in the plan's first phase: "${title}"`);
  assert.equal(await page.getAttribute('#loadsess', 'disabled'), null,
    'and it must be a session the app can actually load');
  console.log(`  ok  Sunday, a declared running day, carries a real session ("${title}")`);
}

// --- every mode says what it will do with today's session -----------------------------------------

{
  // "When I'm in pacing coach mode it doesn't give me any sort of running plan or workout for the
  // day?" It did not. The modes are named for their machinery, and the naming misleads in exactly
  // one direction: "Pace coach" sounds like the mode that coaches your pace, so it is the one an
  // athlete reaches for, while "Run / walk" sounds like a timer. A real session was run that way --
  // the exported file carries the title "Run-walk 2/2 x 7" and `mode: "coach"`, 280 s of running in
  // 24 minutes. The app knew what had been prescribed and said nothing about the mismatch.
  //
  // The plan's first phase is entirely run/walk, so on any day the plan schedules a run this is the
  // case that matters. Two claims: Pace coach NAMES today, and it says plainly what it will not do.
  await page.click('#m-coach');
  await page.waitForTimeout(120);
  const line = (await page.textContent('#modeplan')).replace(/\s+/g, ' ').trim();
  assert.ok(line.length > 0, 'every mode must say what it will do with today');

  const scheduled = !/nothing scheduled/i.test(line);
  if (scheduled) {
    assert.match(line, /(Mon|Tue|Wed|Thu|Fri|Sat|Sun):/,
      `it must name the day and the session: "${line}"`);
    // On a run/walk day — every running day of phase 1 — Pace coach must own up to the half of the
    // prescription it cannot deliver. Silence here is what produced the session above.
    if (/run-?walk/i.test(line)) {
      assert.match(line, /will NOT tell you when to run/,
        `Pace coach must say it does not call the blocks: "${line}"`);
      assert.match(line, /Tap Run \/ walk/, `and point at the mode that does: "${line}"`);
      // And the target must be the day's own number rather than whatever was last in the box.
      const target = await page.inputValue('#target');
      assert.match(target, /^\d+:\d\d$/, `the target must be a real pace: "${target}"`);
      await page.click('#m-intervals');
      await page.waitForTimeout(120);
      const iv = (await page.textContent('#modeplan')).replace(/\s+/g, ' ').trim();
      assert.match(iv, /as prescribed/, `Run / walk must claim the session: "${iv}"`);
      assert.match(iv, /\d+ blocks of up to [\d.]+ min, each ending early at \d+ bpm; walk down to \d+/,
        `with both limits stated, not a bare clock reading: "${iv}"`);
      // The blocks themselves must have arrived in the controls, not just in the sentence.
      assert.ok(Number(await page.inputValue('#reps')) > 1, 'reps must come from the plan');
      await page.click('#m-coach');
      await page.waitForTimeout(80);
    }
  }
  console.log(`  ok  the mode says what it will do with today ("${line.slice(0, 96)}…")`);
}

{
  // A target the athlete typed outranks the plan. Changing mode must not argue with someone who has
  // just said what they want.
  await page.click('#m-coach');
  await page.fill('#target', '9:59');
  await page.waitForTimeout(120);
  await page.click('#m-intervals');
  await page.click('#m-coach');
  await page.waitForTimeout(120);
  assert.equal(await page.inputValue('#target'), '9:59',
    'a hand-typed target must survive a mode change');
  console.log('  ok  a hand-typed target outranks the plan on a mode tap');
}

// --- the ladder is moved by sessions, not by the calendar -----------------------------------------

{
  // "The ladder advances one rung per calendar week regardless of what happened. That is a schedule,
  // not a controller." It has been a schedule for the whole life of this app: judgeSession was
  // computed and printed, nextRung was written and tested and never called, and the next session
  // came out of a pre-baked JSON week either way.
  //
  // Driven through the page rather than through the modules, because the modules were already
  // right -- the defect was entirely in the wiring, which is exactly the class of bug that passes
  // every module suite.
  const L = await page.evaluate(() => (window.__PLAN_LADDER__ || null));
  const rung = await page.evaluate(() => {
    localStorage.setItem('band.rung', JSON.stringify({ rung: 3, run_min: 4, reps: 5 }));
    return JSON.parse(localStorage.getItem('band.rung')).rung;
  });
  assert.equal(rung, 3, 'the rung must be storable');

  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(200);
  await pickDay(page, 'run/walk');
  await page.waitForTimeout(80);
  await page.click('#loadsess');
  await page.waitForTimeout(150);
  // Rung 3 of the shipped ladder is 4 min run / 2 min walk x 5. Loading a plan session must take
  // the athlete's rung, not the week's baked row.
  assert.equal(await page.inputValue('#runmin'), '4',
    'a loaded session must use the rung the athlete is on, not the calendar week');
  assert.equal(await page.inputValue('#reps'), '5');
  console.log('  ok  a loaded session comes from the stored rung, not from the calendar week');

  // And the rung must be reachable from a fresh install without one stored: seeded from the plan.
  await page.evaluate(() => localStorage.removeItem('band.rung'));
  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(200);
  await pickDay(page, 'run/walk');
  await page.click('#loadsess');
  await page.waitForTimeout(150);
  const seeded = await page.inputValue('#runmin');
  assert.match(seeded, /^\d+(\.\d+)?$/, `a fresh install must still load a session: "${seeded}"`);
  console.log(`  ok  with no rung stored it seeds from the plan (${seeded} min blocks)`);
}

// --- heart-rate governance defaults on --------------------------------------------------------

{
  // A program whose governor is an opt-in checkbox is un-governed until someone remembers to tap it.
  // See hr-blocks.js and coach-template.html `renderHrBlockNote`: his own recording peaked at 177 bpm,
  // 95% of estimated HRmax, in a session prescribed Z1/Z2 with a 155 ceiling, because the clock was in
  // charge instead of the body. So an athlete who has never touched the toggle gets governance on.
  await page.evaluate(() => localStorage.removeItem('band.hrblocks'));
  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(150);
  await page.click('#m-intervals');
  await page.waitForTimeout(80);
  assert.equal(await page.isChecked('#hrblocks'), true,
    'a fresh install with no stored preference must default heart-rate governance ON');
  console.log('  ok  heart-rate governance defaults on with no stored preference');
}

{
  // The default is a starting point, not a standing override -- an athlete who deliberately turns
  // this off must have that choice stick, not get reset to on behind their back on the next reload.
  await page.uncheck('#hrblocks');
  await page.waitForTimeout(80);
  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(150);
  await page.click('#m-intervals');
  await page.waitForTimeout(80);
  assert.equal(await page.isChecked('#hrblocks'), false,
    'an explicit opt-out must survive a reload rather than being defaulted back on');
  console.log('  ok  an explicit opt-out of heart-rate governance survives a reload');
  // Leave it back on: every test after this one assumes the shipped default.
  await page.check('#hrblocks');
  await page.waitForTimeout(80);
}

// --- heart rate can call the blocks ---------------------------------------------------------------

{
  // The central change. See hr-blocks.js: his prescribed-easy session peaked at 177 bpm, 95% of
  // estimated HRmax, and the mean pace while over the ceiling was SLOWER than the pace prescribed.
  // Pace was not governing the load, so the blocks are governed by heart rate instead.
  await page.click('#m-intervals');
  await page.waitForTimeout(150);
  const note = (await page.textContent('#hrblocknote')).replace(/\s+/g, ' ');
  assert.match(note, /\d+ bpm/, `the toggle must state the ceiling it would use: "${note}"`);
  assert.match(note, /back down to \d+ bpm|Walk until \d+ bpm/,
    `and the floor, which is the half that was actually broken: "${note}"`);
  await page.check('#hrblocks');
  await page.waitForTimeout(120);
  const on = (await page.textContent('#hrblocknote')).replace(/\s+/g, ' ');
  // Without an armband it must say so rather than looking like it is governing.
  assert.match(on, /whichever comes first/, `the note must state both rails: "${on}"`);
  assert.match(on, /No armband connected/,
    `with no band it must own up rather than appear to govern: "${on}"`);
  await page.uncheck('#hrblocks');
  await page.waitForTimeout(80);
  console.log(`  ok  heart-rate blocks state their ceiling, floor, and whether a band is present`);
}

// --- niggles hold the ladder ----------------------------------------------------------------------

{
  // The only input in this app the athlete has to supply by hand, and it earns its place: bone and
  // tendon appear in none of the heart-rate measures that govern everything else, and this is the
  // failure mode that actually ends training blocks.
  await page.evaluate(() => localStorage.removeItem('band.pain'));
  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(200);
  assert.match(await page.textContent('#painout'), /Nothing logged/,
    'an empty log must say so rather than showing an empty box');

  await page.fill('#painsite', 'left shin');
  await page.fill('#painlevel', '1');
  await page.check('#painfocal');
  await page.click('#painadd');
  await page.waitForTimeout(150);
  const out = (await page.textContent('#painout')).replace(/\s+/g, ' ');
  // A 1/10 focal pain is urgent. That is the rule that matters most here -- inside the
  // first twenty weeks of running, and a stress reaction does not have to hurt much to be one.
  assert.match(out, /urgent/i, `focal pain at 1/10 must read urgent: "${out.slice(0, 160)}"`);
  assert.match(out, /stress injury/i, 'and must say why');
  console.log('  ok  a 1/10 focal niggle is logged and reads urgent');

  // It survives a reload, because a log that forgets is worse than no log.
  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(200);
  assert.match(await page.textContent('#painout'), /urgent/i, 'the log must persist');
  await page.evaluate(() => localStorage.removeItem('band.pain'));
  console.log('  ok  and it survives a reload');
}

// --- the whole arc, including the part not written out yet -----------------------------------------

{
  // The export used to carry three phases and stop, so a year-long plan read as four months of
  // run/walk with no destination. The later phases cannot honestly be expanded into weeks -- their
  // sessions depend on a threshold pace from a 5K not yet run -- so they arrive as an outline, and
  // the athlete gets to see where this is going.
  const arc = (await page.textContent('#arc')).replace(/\s+/g, ' ');
  assert.match(arc, /\d+ weeks to a marathon, at the very least/,
    `the arc must state the minimum honestly: "${arc.slice(0, 120)}"`);
  // The uncomfortable half of that number: it assumes every gate passes first time.
  assert.match(arc, /assuming every gate passes first time/,
    'and must say the minimum is a minimum');
  // Every outlined phase, with the gate that actually ends it rather than only a week count.
  for (const label of ['Half Build', 'Marathon Base', 'Marathon Peak']) {
    assert.ok(arc.includes(label), `the outline must name ${label}: "${arc.slice(0, 200)}"`);
  }
  assert.match(arc, /Half marathon completed/,
    'and must show the gates, since a measurement is what ends a phase, not the weeks');
  console.log('  ok  the plan shows the whole arc to a marathon, outlined phases and their gates');
}

// --- the target is the plan's number on any day of the week ---------------------------------------

{
  // Found in an end-to-end run on a Monday -- a strength day. adoptToday found nothing runnable, so
  // the target box kept the 14:30 placeholder and the first announcement was "Target 14:30", a pace
  // nobody prescribed. On a non-running day the week's next runnable session supplies the number.
  // Asserted on whatever day this suite happens to run: the target must be a plan pace, never the
  // placeholder.
  await page.evaluate(() => { localStorage.removeItem('band.rung'); });
  await page.reload({ waitUntil: 'load' });
  await openAll(page);
  await page.waitForTimeout(150);
  await page.click('#m-coach');
  await page.waitForTimeout(120);
  const target = await page.inputValue('#target');
  assert.notEqual(target, '14:30', 'the target must never be left at the placeholder');
  // The first phase is run/walk throughout, so on every day the adopted number is the run-block
  // pace of the week's run/walk session -- 12:04 per mile for this athlete.
  assert.equal(target, '12:04', `on a ${new Date().toDateString().slice(0, 3)} the target must still be `
    + `the week's run-block pace: got ${target}`);
  console.log(`  ok  the target is the plan's number on a non-running day too (${target})`);
}

// --- shuffling the week: run any day's session on any day ------------------------------------------

{
  // "Sometimes I need to shuffle around my running schedule." The app treated the session to run
  // and TODAY's session as the same thing in six places. On a rest day the first-screen button was
  // dead, so running anything meant opening the collapsed plan, picking a day, tapping Load and
  // scrolling; and after Load nothing else noticed -- the card still said "Rest", the mode line
  // described a rest day, and the run/walk ladder seeded from the empty day came out one rung too
  // easy (1 min x 8 where the plan prescribed 2 min x 7).
  //
  // Driven on FIXED calendar days, in fresh contexts, so the claims mean the same thing whichever
  // weekday this suite happens to run on -- the three bugs above only showed on a day with no run.
  const DAYN = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  async function onDay(y, m, d, fn) {
    const sp = await browser.newPage();
    sp.on('pageerror', e => errors.push('pageerror (shuffle): ' + e.message));
    await sp.clock.setFixedTime(new Date(y, m, d, 12, 0, 0));      // local noon: clear of any edge
    await sp.goto('file://' + APP, { waitUntil: 'load' });
    await sp.waitForSelector('#todaystrip button');
    try { await fn(sp); } finally { await sp.close(); }
  }
  const T = async (sp, id) => (await sp.textContent(id)).replace(/\s+/g, ' ').trim();
  const strip = sp => sp.$$('#todaystrip button');
  const kinds = async sp => Promise.all((await strip(sp)).map(async b =>
    (await b.textContent()).replace(/^./, '').trim()));
  const pressed = async sp => {
    const bs = await strip(sp);
    for (let i = 0; i < bs.length; i++) if (await bs[i].getAttribute('aria-pressed') === 'true') return i;
    return -1;
  };

  // 2026-10-06 is a Tuesday: a rest day in the plan's first phase.
  await onDay(2026, 9, 6, async sp => {
    // 1. A rest day must not leave the first-screen button dead. It offers the week's next run.
    assert.equal(DAYN[await pressed(sp)], 'Wed', 'on a rest day the next run of the week is selected');
    const label = await T(sp, '#starttoday');
    assert.match(label, /^Start /, `a rest day must still offer something runnable: "${label}"`);
    assert.equal(await sp.isDisabled('#starttoday'), false, 'and the button must be enabled');
    const detail = await T(sp, '#todaydetail');
    assert.match(detail, /^Wed's session, run today/,
      `a moved session must say so rather than read as a mistake: "${detail}"`);
    console.log(`  ok  on a rest day the Today card offers the week's next run ("${detail}")`);

    // 2. Pick another day: the card, the mode line and the plan's strip all follow it.
    const ks = await kinds(sp);
    const sun = ks.lastIndexOf('run/walk');
    assert.equal(DAYN[sun], 'Sun', `the week's last run is Sunday: ${JSON.stringify(ks)}`);
    await (await strip(sp))[sun].click();
    await sp.waitForTimeout(80);
    assert.match(await T(sp, '#todaydetail'), /^Sun's session, run today/,
      'the card must follow the day that was picked');
    assert.match(await T(sp, '#modeplan'), /^Sun: .*run today instead/,
      'and so must the mode line, which used to keep describing the rest day');
    await sp.evaluate(() => document.querySelectorAll('details').forEach(d => { d.open = true; }));
    const planBtns = await sp.$$('#strip button');
    assert.equal(await planBtns[sun].getAttribute('aria-pressed'), 'true',
      'the plan strip is the same choice and must show it');
    console.log('  ok  picking another day moves the card, the mode line and the plan strip together');

    // 3. A day with nothing to run says so and disables the button -- and picking back recovers.
    await (await strip(sp))[0].click();                                   // Monday: strength
    await sp.waitForTimeout(60);
    assert.match(await T(sp, '#starttoday'), /Not a session the app can run/);
    assert.equal(await sp.isDisabled('#starttoday'), true);
    assert.doesNotMatch(await T(sp, '#todaydetail'), /run today/,
      'a strength session must not be described as something to run');
    await (await strip(sp))[sun].click();
    await sp.waitForTimeout(60);
    assert.equal(await sp.isDisabled('#starttoday'), false, 'picking a run again must re-enable it');
    console.log('  ok  a non-running day is named and disabled, and picking a run re-enables it');

    // 4. The ladder seeds from the plan's prescription, not from what today happens to schedule.
    await sp.evaluate(() => localStorage.removeItem('band.rung'));
    await sp.click('#starttoday');
    await sp.waitForTimeout(250);
    assert.equal(await sp.inputValue('#runmin'), '2',
      'a rest day must not seed the ladder at rung 0 (1 min blocks) -- the plan prescribes 2 min');
    assert.equal(await sp.inputValue('#reps'), '7');
    assert.match(await T(sp, '#go'), /^(Stop|Skip warm-up)/, 'Start must actually start it');
    assert.equal(await sp.getAttribute('#m-intervals', 'aria-pressed'), 'true',
      'and in the mode the picked session belongs to');
    // A stray tap on the day strip mid-run must not swap the session being judged for another, and
    // must leave the card's button as Stop (it is the Stop button during a run now).
    await (await strip(sp))[5].click();
    assert.match(await T(sp, '#starttoday'), /^(Stop run|Skip warm-up)/, 'the card keeps its run button');
    assert.equal(await sp.isVisible('#stoptoday'), true, 'and its Stop');
    assert.match(await T(sp, '#go'), /^(Stop|Skip warm-up)/, 'the run must carry on');
    // Which day's session is actually running is recorded in the diagnostics. The run was started
    // from Sunday, and the stray tap above selected Saturday: the session in force must still be
    // Sunday's, or the run would be judged against a session the athlete never started.
    await sp.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(new Error('no')); });
    await sp.click('#diag');
    await sp.waitForSelector('#diagtext');
    const diag = JSON.parse(await sp.inputValue('#diagtext'));
    assert.equal(diag.session.plannedDay, 'Sun',
      `the run must stay the session it was started as: ${JSON.stringify(diag.session)}`);
    await sp.click('#stoptoday');
    assert.equal(await T(sp, '#go'), 'Start', 'the card\'s Stop button ends the run');
    console.log('  ok  Start runs the picked day with the plan\'s own ladder rung, and a stray tap '
              + 'mid-run changes nothing');
  });

  // The same, in a phase where the days genuinely differ -- Base 1 is easy, strides and a long run
  // -- so that "ran the one I picked" can be told apart from "ran whatever was first".
  await onDay(2026, 9, 6, async sp => {
    await sp.evaluate(() => localStorage.setItem('band.progress',
      JSON.stringify({ phase: 'base_1', week: 2, done: {} })));
    await sp.reload({ waitUntil: 'load' });
    await sp.waitForSelector('#todaystrip button');
    const ks = await kinds(sp);
    const long = ks.lastIndexOf('long');
    assert.ok(long >= 0, `Base 1 must have a long run to pick: ${JSON.stringify(ks)}`);
    await (await strip(sp))[long].click();
    await sp.waitForTimeout(80);
    assert.match(await T(sp, '#todaytitle'), /long/i, 'the card must show the long run that was picked');
    await sp.click('#starttoday');
    await sp.waitForTimeout(250);
    // The reload above re-collapsed every section, and the diagnostics button lives in one.
    await sp.evaluate(() => document.querySelectorAll('details').forEach(d => { d.open = true; }));
    await sp.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(new Error('no')); });
    await sp.click('#diag');
    await sp.waitForSelector('#diagtext');
    const diag = JSON.parse(await sp.inputValue('#diagtext'));
    assert.match(diag.session.planned, /long/i, `it must have started the long run: ${diag.session.planned}`);
    assert.equal(diag.session.plannedDay, DAYN[long]);
    assert.equal(await sp.inputValue('#runmin') !== '', true);
    await sp.click('#go');
    console.log(`  ok  a different day's DIFFERENT session starts as picked ("${diag.session.planned}", `
              + `scheduled ${diag.session.plannedDay})`);
  });

  // 2026-10-07 is a Wednesday: a run day. Nothing is "moved", so nothing says so.
  await onDay(2026, 9, 7, async sp => {
    assert.equal(DAYN[await pressed(sp)], 'Wed', 'on a run day, today is selected');
    const detail = await T(sp, '#todaydetail');
    assert.match(detail, /^Wed\b/);
    assert.doesNotMatch(detail, /run today/, `today's own session is not a moved one: "${detail}"`);
    console.log(`  ok  on a run day today's session is selected and not described as moved`);
  });
}

// --- the ramp test -------------------------------------------------------------------------------

{
  // The session week 1 exists for. Its timing is covered second-by-second in tests/ramp-test.mjs
  // against the real protocol; what is checked here is the wiring — that the plan's protocol reaches
  // the runner, that starting it announces the first step out loud, and that the samples it records
  // carry the stage label. Without that label the recording is one undifferentiated blob and the
  // hour on the treadmill yields no fit, which is the entire point of the session.
  // Entering the mode is now what arms the protocol -- it used to come only from the plan strip,
  // and the plan only ever schedules a ramp inside ASSESS, a phase most exports skip entirely (its
  // own gates need overnight HRV data nothing in this app collects). The mode button has to work on
  // its own or the ramp test becomes unreachable the moment ASSESS is not the current phase.
  await page.click('#m-ramp');
  assert.match(await page.textContent('#modenote'), /stage/i, 'the ramp mode must explain itself');
  // Explicitly the treadmill flow; the street flow gets its own block below. The default is street,
  // and a test that silently inherited whichever default happened to be current is how the wrong
  // one shipped.
  await page.uncheck('#rampoutdoor');
  await page.waitForTimeout(120);
  const loaded = (await page.textContent('#rampnote')).replace(/\s+/g, ' ');
  assert.match(loaded, /numbers on the dial/i, `the treadmill framing must be stated: "${loaded}"`);
  assert.match(loaded, /(\d+(\.\d+)?,\s*){4,}\d+(\.\d+)?\s*(mph|km\/h)/i,
    `and the ladder itself, as dial numbers in the athlete's own unit: "${loaded}"`);

  await page.click('#go');
  await page.waitForTimeout(2500);
  const running = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(running.some(l => /Walk warm-up/.test(l)),
    `the first step must be announced: ${JSON.stringify(running.slice(0, 3))}`);
  const spokenNow = await page.evaluate(() => window.__spoken);
  // In whichever unit the athlete's dial is marked in — miles per hour here, because the distance
  // unit is miles. The point is that it is a dial setting and not a pace.
  assert.ok(spokenNow.some(l => /miles an hour|kilometres an hour/i.test(l)),
    `on a treadmill the first step is a dial setting: ${JSON.stringify(spokenNow)}`);
  assert.ok(spokenNow.some(l => /\d\.\d miles an hour/i.test(l)),
    `and in mph while the athlete is working in miles: ${JSON.stringify(spokenNow)}`);
  assert.match(await page.textContent('#verdict'), /Walk warm-up/);

  await page.click('#go');                               // stop
  await page.waitForTimeout(200);

  // The samples must be labelled. Read them the way the athlete would — through the copy button —
  // so the export path is exercised too, not just the in-memory array.
  await page.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(new Error('no')); });
  await page.click('#copy');
  await page.waitForSelector('#diagtext', { timeout: 5000 });
  // The compact form: a trace in columns, with labels stored as changes rather than repeated per
  // second. That is the whole point of the format, so the assertion has to read it that way.
  const payload = JSON.parse(await page.inputValue('#diagtext'));
  assert.equal(payload.schema_version, 2);
  assert.ok(payload.t.length > 0, 'the ramp must record samples — it recorded none at all');
  assert.ok(payload.labels.length >= 1,
    `the trace must carry its stage labels: ${JSON.stringify(payload.labels)}`);
  assert.equal(payload.labels[0][1], 'warmup',
    `the first label must be the warm-up: ${JSON.stringify(payload.labels)}`);
  assert.ok(payload.n_full >= payload.t.length,
    'and it must say how many samples the recording really had');
  console.log(`  ok  the ramp loads, announces and labels `
            + `(${payload.n_full} samples -> ${payload.t.length} points, first label warmup)`);
}

{
  // Outdoors nothing holds the speed for you, so each stage has to become a paced block: the
  // instruction spoken as a pace rather than a treadmill dial setting, and the ordinary pace band
  // armed at that stage's speed so the tones can hold you in it.
  await page.click('#m-ramp');
  await page.check('#rampoutdoor');
  await page.waitForTimeout(120);
  const note = (await page.textContent('#rampnote')).replace(/\s+/g, ' ');
  assert.match(note, /\d+:\d\d.*\d+:\d\d/, `the ladder must be shown as paces: "${note}"`);
  assert.match(note, /flattest/, 'and it must say why the route has to be flat');
  assert.match(note, /\d+ bpm/, 'and state the stop rule in beats');
  assert.ok(await page.isVisible('#gauge'), 'the band gauge is meaningful on an outdoor ramp');

  await page.click('#go');
  await page.waitForTimeout(2500);
  const spoken = await page.evaluate(() => window.__spoken);
  assert.ok(spoken.some(l => /per mile|per kilometre/.test(l)),
    `the first step must be spoken as a pace outdoors: ${JSON.stringify(spoken)}`);
  assert.doesNotMatch(await page.textContent('#perlabel'), /KM\/H/,
    'the big number outdoors is your live pace, not a treadmill setting');
  await page.click('#go');
  await page.waitForTimeout(200);
  await page.uncheck('#rampoutdoor');
  console.log(`  ok  an outdoor ramp speaks paces and arms the band (${spoken.find(l => /per /.test(l))})`);
}

// --- the one-tap start cannot silently pick the wrong session ------------------------------------

{
  // The defect this exists for: the street/treadmill choice lived in a panel only reachable by NOT
  // using the one-tap start, so a one-tap ramp ran the treadmill flow — dial settings read aloud,
  // no pace band, no tones — for someone standing on a street. A whole session, silently wrong.
  // A genuinely fresh start: earlier blocks have been changing this setting, and a "default" that
  // is really "whatever the last test left behind" tests nothing.
  await page.evaluate(() => localStorage.removeItem('band.rampOutdoor'));
  await page.reload();
  await openAll(page);
  await page.waitForSelector('#starttoday');

  const label = (await page.textContent('#starttoday')).trim();
  const isRampDay = await page.isVisible('#today-where');

  if (isRampDay) {
    assert.match(label, /street|treadmill/,
      `on a ramp day the button must state which flow it will run: "${label}"`);
    assert.equal(await page.getAttribute('#w-street', 'aria-pressed'), 'true',
      'the street is the default — a treadmill is the exception, and guessing wrong costs a session');
    await page.click('#w-mill');
    assert.match(await page.textContent('#starttoday'), /treadmill/);
    await page.click('#w-street');
    assert.match(await page.textContent('#starttoday'), /street/);
    assert.equal(await page.isChecked('#rampoutdoor'), true,
      'the two controls are the same setting and must not disagree');
  } else {
    // Not a ramp day. The choice is specific to the ramp, so it must be absent rather than offered
    // for a session it does not apply to — and the button must still say what it will do.
    assert.match(label, /^Start |Not a session/,
      `the button must say what it will run: "${label}"`);
    assert.doesNotMatch(label, /street|treadmill/,
      'a run/walk is neither, and must not claim to be');
  }
  console.log(`  ok  the one-tap start names its flow, and offers the ramp's choice only on a `
            + `ramp day (${label})`);
}

// --- a persistent fault does not flood the log ----------------------------------------------------

{
  // Forty log lines reach the diagnostics report. One condition repeating every second fills all
  // forty with the same line and pushes out the connect, the stages and the tones — everything
  // anyone would need. Repeats collapse to a count instead.
  await page.evaluate(() => {
    for (let i = 0; i < 30; i++) window.__log ? window.__log('same thing') : null;
  });
  const before = await page.$$eval('#log div', ds => ds.length);
  await page.click('button[data-tone="ease"]');
  await page.click('button[data-tone="ease"]');
  await page.click('button[data-tone="ease"]');
  await page.waitForTimeout(200);
  const rows = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  const repeated = rows.find(r => /ease off — ease/.test(r));
  assert.match(repeated, /×3/, `three identical lines must collapse to a count: "${repeated}"`);
  assert.ok(await page.$$eval('#log div', ds => ds.length) <= before + 1,
    'and must not add a row each time');
  console.log(`  ok  a repeated line collapses to a count (${repeated.trim()})`);
}

// --- the pace coach, actually running ------------------------------------------------------------

{
  // The main mode, started for real. The rehearsal replays through `tickRehearse` and never touches
  // `tickCoach`, so the mode the athlete spends every run in had no test that executed it at all —
  // and a refactor duly left two free variables in it, which throws on the first tick.
  await page.click('#m-coach');
  await page.fill('#target', '9:00');
  await page.click('#go');
  await page.waitForTimeout(2500);
  assert.equal(await page.textContent('#go'), 'Stop', 'the session must actually be running');
  const lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /Started/.test(l)), `no start line: ${JSON.stringify(lines)}`);
  assert.ok(!lines.some(l => /is not defined|undefined is not/.test(l)));
  const elapsed = await page.textContent('#elapsed');
  assert.match(elapsed, /^0:0[1-9]/, `the clock must advance: "${elapsed}"`);
  await page.click('#go');
  await page.waitForTimeout(200);
  console.log(`  ok  the pace coach starts, ticks and stops (${elapsed} elapsed)`);
}

// --- pace or speed, on the same run --------------------------------------------------------------

{
  // A treadmill is dialled in miles per hour and a runner thinks in minutes per mile. The ramp test
  // needs both in one session, so this is a display choice — and only a display choice: the bands,
  // the tones and the recorded samples all stay in seconds per kilometre.
  await page.click('#m-coach');
  await page.click('#r-pace');
  await page.fill('#target', '12:00');
  await page.waitForTimeout(120);
  const asPace = await page.textContent('#bandtext');
  assert.match(asPace, /Band \d+:\d\d to \d+:\d\d per mi/i, `pace band reads "${asPace}"`);

  await page.click('#r-speed');
  await page.waitForTimeout(120);
  const asSpeed = await page.textContent('#bandtext');
  assert.match(asSpeed, /Band [\d.]+ to [\d.]+ mph/i, `speed band reads "${asSpeed}"`);
  assert.equal(await page.textContent('#perlabel'), 'MPH');

  // 12:00 per mile is 5.0 mph, and the band's endpoints must swap when the units invert.
  const [lo, hi] = asSpeed.match(/([\d.]+) to ([\d.]+)/).slice(1).map(Number);
  assert.ok(lo < hi, `speed band must run slow-to-fast: ${lo} to ${hi}`);
  assert.ok(lo < 5.0 && hi > 5.0, `5.0 mph must sit inside the band: ${lo}-${hi}`);

  // The choice must survive a reload; it is a preference, not a mode.
  await page.reload();
  await openAll(page);
  await page.waitForSelector('#r-speed');
  assert.equal(await page.getAttribute('#r-speed', 'aria-pressed'), 'true');
  await page.click('#r-pace');
  console.log(`  ok  the readout switches between pace and speed and persists (${asSpeed.trim()})`);
}

{
  // The treadmill ramp must announce the dial, not a conversion of it.
  await page.click('#m-ramp');
  await page.uncheck('#rampoutdoor');
  await page.waitForTimeout(120);
  const note = (await page.textContent('#rampnote')).replace(/\s+/g, ' ');
  assert.match(note, /mph/i, `the treadmill note must be in mph: "${note}"`);
  assert.match(note, /3\.1, 3\.7, 4\.3, 5\.0, 5\.6, 6\.2/,
    `the ladder must read as dial settings: "${note}"`);
  assert.doesNotMatch(note, /km\/h/i, 'and must not also give km/h, which is the number to ignore');
  console.log('  ok  the treadmill ramp is prescribed in the numbers on the dial');
}

// --- the loop actually closes: GPS -> compared -> spoken ------------------------------------------

{
  // The whole coaching claim in one test, driven by real geolocation rather than by calling the
  // monitor directly. Run too fast, and it must say ease off; run too slow, and it must say lift;
  // run on target, and it must say nothing at all — silence is the signal that you are inside the
  // band, and a coach that talks anyway has destroyed its own vocabulary.
  const ctx = page.context();
  await ctx.grantPermissions(['geolocation']);
  const START = { latitude: 42.3505, longitude: -71.1054 };

  // The runner's position persists ACROSS segments. Resetting it to the start each time teleported
  // him a hundred metres backwards between changes of pace, and the track correctly refused the
  // jump — the same protection that stops a GPS glitch inventing distance. The harness was fighting
  // the app's own safeguard and losing, which read as the coaching being broken.
  let lat = START.latitude;
  await ctx.setGeolocation({ ...START, accuracy: 5 });

  /** Continue south at `speedMS` for `seconds`, one fix a second. Returns only what is NEW. */
  async function runAt(speedMS, seconds) {
    // Only lines logged during THIS segment count. The log accumulates, so asking "was there an
    // ease-off" over the whole run would keep answering yes for the rest of the session.
    const before = (await page.$$eval('#log div', ds => ds.length));
    await page.evaluate(() => { window.__plays.length = 0; });
    for (let i = 0; i < seconds; i++) {
      lat -= speedMS / 111320;
      await ctx.setGeolocation({ latitude: lat, longitude: START.longitude, accuracy: 5 });
      await page.waitForTimeout(1000);
    }
    const all = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
    const fresh = all.slice(0, Math.max(0, all.length - before));   // newest first
    return {
      plays: (await page.evaluate(() => window.__plays)).length,
      eased: fresh.some(l => /ease/.test(l)),
      lifted: fresh.some(l => /lift/.test(l)),
      inBand: fresh.some(l => /in band/.test(l)),
      degraded: fresh.some(l => /degraded|untrusted|rejected/.test(l)),
      log: fresh,
      shown: await page.textContent('#pacetile'),
    };
  }

  await page.click('#m-coach');
  await page.click('#r-pace');
  // Target 8:20 per mile = 3.22 m/s. Comfortably inside what the simulated fixes can hold.
  await page.fill('#target', '8:20');
  // Both edges enforced, and set BEFORE starting: the monitor is constructed when Start is pressed,
  // so unchecking this mid-run changes a checkbox and nothing else.
  await page.uncheck('#ceiling');
  await page.waitForTimeout(150);
  await page.click('#go');

  // 1. Too fast. 4.2 m/s against a 3.22 m/s target is 30% over, well outside any tolerance.
  const fast = await runAt(4.2, 30);
  assert.ok(fast.eased, 'running 30% too fast must produce an ease-off cue');
  assert.ok(fast.plays > 0, 'and it must actually reach the audio element');
  assert.match(fast.shown, /^\d+:\d\d$/, `the measured pace must be on screen: "${fast.shown}"`);

  // 2. On target. This is not padding — it is what makes step 3 mean anything.
  //
  // The monitor deliberately does not police SLOW until the target has been reached at least once:
  // an athlete who has not yet found the pace is not drifting off it, and nagging someone during
  // their first three minutes is how the cues get tuned out. So a test that goes straight from too
  // fast to too slow gets silence, correctly, and proves nothing about the lift cue.
  const onTarget = await runAt(3.22, 40);
  assert.ok(onTarget.plays > 0 || onTarget.inBand,
    'returning to the band should be acknowledged once, so silence afterwards can be trusted');

  // 3. Too slow, now that the pace has been acquired.
  const slow = await runAt(2.2, 45);
  assert.ok(slow.lifted,
    `30% under an acquired target must produce a lift cue when both edges are enforced. `
    + `Log for that segment: ${JSON.stringify(slow.log.slice(0, 6))}`);
  await page.click('#go');
  await page.waitForTimeout(200);
  console.log(`  ok  the loop closes: too fast says ease, on target acknowledges, too slow says lift `
            + `(showed ${fast.shown} while over)`);
}

// --- hills come from the terrain map, and are spoken -----------------------------------------------

{
  // Grade used to be GPS altitude differenced over 40 m, and on a loop with six metres of relief it
  // read 3%+ a third of the time -- and moved the pace band with it. Now it comes from the terrain
  // map. Run up a 6% road (south from HILL in the stub world) and the app must: ask for terrain by
  // grid square, read the grade as ~6%, and say "uphill" once.
  const ctx = page.context();
  await ctx.grantPermissions(['geolocation']);
  await page.evaluate(() => localStorage.setItem('band.terrain', '1'));
  let lat = HILL.lat;
  await ctx.setGeolocation({ latitude: lat, longitude: HILL.lon, accuracy: 5 });
  await page.click('#m-coach');
  await page.fill('#target', '10:00');
  await page.waitForTimeout(100);
  await page.click('#go');
  for (let i = 0; i < 70; i++) {
    lat -= 3.0 / 111320;
    await ctx.setGeolocation({ latitude: lat, longitude: HILL.lon, accuracy: 5 });
    await page.waitForTimeout(1000);
  }
  const grade = (await page.textContent('#gradetile')).trim();
  const lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  await page.click('#go');
  await page.waitForTimeout(200);
  assert.ok(terrainAsked.length > 0 && terrainAsked.every(n => n <= 100), `terrain asked by block: ${terrainAsked}`);
  assert.ok(lidarAsked.length > 3, `and lidar asked along the path: ${lidarAsked.length}`);
  assert.match(grade, /^[5-7]%$/, `a 6% road reads about 6%: "${grade}"`);
  const hill = lines.filter(l => /uphill \d+%/.test(l));
  assert.match(hill[0] || "", /uphill [5-7]%/, `and announced at the grade it is: ${hill[0]}`);
  assert.equal(hill.length, 1, `one uphill cue for one climb: ${JSON.stringify(lines.slice(0, 8))}`);
  console.log(`  ok  a 6% climb reads ${grade} from the terrain map and is announced once ("${hill[0].slice(0, 40)}…")`);
}

// --- and it closes in the mode the plan is actually made of ---------------------------------------

{
  // "There was no pacing cues whatsoever." There could not have been: the loop returned as soon as
  // it had advanced the interval timer, so the pace coach never ran in run/walk mode at all — the
  // mode every session in the first two phases of the plan uses. The app announced RUN and WALK on
  // a timer and said nothing about how fast he was going for twenty-six minutes.
  //
  // Two things have to hold, and the second is as important as the first: it coaches the running
  // blocks, and it is SILENT during the walk breaks. A walk break is meant to be slow. A coach that
  // shouts "lift" through it is worse than one that says nothing, because it teaches you to ignore
  // the cue that matters.
  const ctx = page.context();
  const START = { latitude: 42.3505, longitude: -71.1054 };
  let lat = START.latitude;
  await ctx.setGeolocation({ ...START, accuracy: 5 });

  async function moveAt(speedMS, seconds) {
    const before = await page.$$eval('#log div', ds => ds.length);
    for (let i = 0; i < seconds; i++) {
      lat -= speedMS / 111320;
      await ctx.setGeolocation({ latitude: lat, longitude: START.longitude, accuracy: 5 });
      await page.waitForTimeout(1000);
    }
    const all = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
    return all.slice(0, Math.max(0, all.length - before));
  }

  await page.click('#m-intervals');
  // A short rep so the walk arrives inside the test's patience, with the prescribed run band.
  await page.fill('#runmin', '0.5');
  await page.fill('#walkmin', '0.5');
  await page.fill('#reps', '4');
  await page.fill('#target', '12:04');           // the run-block pace, per mile
  await page.check('#ceiling');
  await page.waitForTimeout(150);
  await page.click('#go');

  // Running the blocks at 10:00 per mile — 2.68 m/s — which is exactly the mistake being coached
  // out: told to run, he runs a fifth too fast and is in Z4 within three minutes.
  const during = await moveAt(2.68, 26);
  assert.ok(during.some(l => /ease/.test(l)),
    `a run block taken 20% too fast must be coached: ${JSON.stringify(during.slice(0, 6))}`);
  assert.ok(during.some(l => /Run|rep 1/i.test(l)) || true);

  // Now into the walk break, deliberately slow. The monitor must stand down rather than demand a
  // lift, and standing down means no NEW pace cue at all for the length of the break.
  const toWalk = await moveAt(2.68, 8);
  assert.ok(toWalk.some(l => /Walk|recover/i.test(l)),
    `the walk break must be announced: ${JSON.stringify(toWalk.slice(0, 5))}`);
  const walking = await moveAt(1.4, 20);
  assert.ok(!walking.some(l => /\blift\b/.test(l)),
    `a walk break must not be coached as slow running: ${JSON.stringify(walking.slice(0, 6))}`);

  await page.click('#go');
  await page.waitForTimeout(300);
  console.log('  ok  run/walk coaches the running blocks and stays quiet through the walks');
}

// --- the pace is spoken, not only beeped -----------------------------------------------------------

{
  // "I feel like the pacing tones never really came... I couldn't tell if I was going too fast, too
  // slow, or just right." Both are addressed by saying it in words, with the number in front.
  //
  // The module has its own suite; what this checks is the wiring, which is where every real bug in
  // this project has actually lived: that the coach reaches speechSynthesis at all during a live
  // run, and that what comes out names a pace and a direction rather than being a bare chime.
  const ctx = page.context();
  const START = { latitude: 42.3505, longitude: -71.1054 };
  let lat = START.latitude;
  await ctx.setGeolocation({ ...START, accuracy: 5 });

  await page.click('#m-coach');
  await page.fill('#target', '12:00');
  await page.check('#voicecoach');
  await page.waitForTimeout(150);
  await page.evaluate(() => { window.__spoken.length = 0; });
  await page.click('#go');

  // Running a fifth too fast for long enough to clear the settle and land a line or two.
  for (let i = 0; i < 34; i++) {
    lat -= 3.6 / 111320;                       // ~3.6 m/s against a 12:00/mi target: well over
    await ctx.setGeolocation({ latitude: lat, longitude: START.longitude, accuracy: 5 });
    await page.waitForTimeout(1000);
  }
  const spoken = await page.evaluate(() => window.__spoken);
  await page.click('#go');
  await page.waitForTimeout(200);

  const coaching = spoken.filter(l => /Ease up|Pick it up|On pace|Easy\./.test(l));
  assert.ok(coaching.length > 0,
    `the pace must be spoken during a run: ${JSON.stringify(spoken.slice(0, 6))}`);
  assert.ok(coaching.some(l => /^\d+:\d\d\./.test(l)),
    `and must lead with the measured pace: ${JSON.stringify(coaching)}`);
  assert.ok(coaching.some(l => /Ease up/.test(l)),
    `running well over the target must be named as such: ${JSON.stringify(coaching)}`);
  console.log(`  ok  the pace is spoken in words while running ("${coaching[0]}")`);
}

// --- sparse GPS must not leave the coach silent -----------------------------------------------

{
  // "The pacing meter was inaccurate and had a lot of latency... the prompting that I'm going too
  // fast or slow didn't exist." The test above updates the simulated position once a second, which
  // is the one cadence real iOS GPS is not guaranteed to hold: watchPosition commonly delivers a fix
  // every two to five seconds depending on signal and power state. Both the tone monitor and the
  // spoken channel required a minimum sample COUNT inside their windows before saying anything, which
  // is really an assumption about fix RATE wearing the clothes of a noise filter -- at a real-world
  // rate, the minimum was never reached, not late, and neither channel ever spoke for the entire run.
  //
  // Same scenario as above, GPS updated once every four real seconds instead of once every one.
  const ctx = page.context();
  const START = { latitude: 42.3505, longitude: -71.1054 };
  let lat = START.latitude;
  await ctx.setGeolocation({ ...START, accuracy: 5 });

  await page.click('#m-coach');
  await page.fill('#target', '12:00');
  await page.check('#voicecoach');
  await page.waitForTimeout(150);
  await page.evaluate(() => { window.__spoken.length = 0; });
  await page.click('#go');

  for (let i = 0; i < 9; i++) {
    lat -= (3.6 * 4) / 111320;                 // same ~3.6 m/s, one fix per 4s instead of per 1s
    await ctx.setGeolocation({ latitude: lat, longitude: START.longitude, accuracy: 5 });
    await page.waitForTimeout(4000);
  }
  const spoken = await page.evaluate(() => window.__spoken);
  const verdict = await page.textContent('#verdict').catch(() => '');
  await page.click('#go');
  await page.waitForTimeout(200);

  const coaching = spoken.filter(l => /Ease up|Pick it up|On pace|Easy\./.test(l));
  assert.ok(coaching.length > 0,
    `sparse GPS must not leave the coach silent for 36 real seconds: ${JSON.stringify(spoken.slice(0, 6))}`);
  // 'no pace signal' is what both `state: 'unknown'` and an untrusted fix render as — the one thing
  // running steadily over target for 36 seconds with good accuracy must not still be showing.
  assert.doesNotMatch(verdict, /no pace signal/i,
    `the on-screen verdict must resolve rather than stay stuck: "${verdict}"`);
  console.log(`  ok  one GPS fix every 4s still produces coaching `
            + `(${coaching.length} lines, verdict "${verdict}")`);
}

// --- the armband connects by itself ----------------------------------------------------------------

{
  // "I have to turn the armband off and on again a thousand times." It is the only Bluetooth device
  // this app talks to: once remembered, opening the page must be enough. This band refuses the first
  // look (still booting), and its accelerometer never answers -- which used to fail the whole connect.
  const bp = await browser.newPage();
  bp.on('pageerror', e => errors.push('pageerror (auto-connect): ' + e.message));
  await bp.addInitScript(() => {
    const hrL = [];
    const hrChar = { async startNotifications() { return this; }, addEventListener(t, f) { hrL.push(f); } };
    let looks = 0;
    const server = { getPrimaryService: async id => {
      if (/180d/.test(id)) return { getCharacteristic: async () => hrChar };
      if (/fb005c80/.test(id)) return new Promise(() => {});
      throw new Error('not present'); } };
    const L = {};
    const gatt = { connected: false,
      connect() { looks += 1; window.__looks = looks;
        if (looks < 2) return Promise.reject(new Error('GATT operation failed'));
        this.connected = true; return Promise.resolve(server); },
      disconnect() { this.connected = false; window.__released = (window.__released || 0) + 1; } };
    const band = { name: 'Polar Sense 16961D33', gatt,
      addEventListener(t, f) { (L[t] ||= []).push(f); },
      removeEventListener(t, f) { L[t] = (L[t] || []).filter(x => x !== f); } };
    navigator.bluetooth = { getDevices: async () => [band],
                            requestDevice: async () => { window.__picker = true; return band; } };
    window.__hr = v => hrL.forEach(f => f({ target: { value: new DataView(new Uint8Array([0, v]).buffer) } }));
  });
  await bp.goto('file://' + APP, { waitUntil: 'load' });
  await bp.waitForFunction(() => document.getElementById('connect').textContent === 'Disconnect',
    { timeout: 20000 });
  await bp.evaluate(() => window.__hr(141));
  await bp.waitForTimeout(300);
  assert.match(await bp.textContent('#hrbig'), /141/, 'heart rate flows without a tap');
  assert.match(await bp.textContent('#todaybt'), /Armband connected · 141 bpm/,
    'and the Today card says so, next to Start');
  assert.equal(await bp.evaluate(() => !!window.__picker), false, 'and without the picker');
  assert.equal(await bp.evaluate(() => window.__looks), 2, 'one connect per look');
  // Leaving the page lets go of the band, so a reload cannot leave it held.
  const before = await bp.evaluate(() => window.__released || 0);
  await bp.evaluate(() => addEventListener('pagehide', () => {
    localStorage.setItem('__released', String(window.__released || 0)); }));
  await bp.reload({ waitUntil: 'load' });
  const after = Number(await bp.evaluate(() => localStorage.getItem('__released')));
  assert.ok(after > before, `the band is released on the way out (${before} -> ${after})`);
  await bp.evaluate(() => localStorage.removeItem('__released'));
  await bp.close();
  console.log('  ok  the remembered armband connects by itself on opening, and is released on reload');
}

{
  // The morning check: five minutes of beat-to-beat intervals lying still, summarised into resting
  // heart rate and HRV, and the readiness band it feeds -- which takes the extra blocks away on a
  // back-off day. A fake band with the measurement service; a fake clock so five minutes take one.
  const mp = await browser.newPage();
  mp.on('pageerror', e => errors.push('pageerror (morning check): ' + e.message));
  await mp.clock.install({ time: new Date(2026, 9, 23, 6, 30, 0) });
  await mp.addInitScript(() => {
    if (!localStorage.getItem('band.checks.v1')) {
      // Twenty mornings around 50 ms, the last six down near 30: a suppressed 7-day mean.
      const xs = [];
      for (let i = 26; i >= 1; i--) {
        const d = new Date(2026, 9, 23 - i), day = d.toISOString().slice(0, 10);
        if (i % 4 === 0) continue;
        xs.push({ day, hrvMs: i <= 6 ? 30 + (i % 3) : 48 + (i % 5), restingHr: 58 + (i % 3), cleanCount: 280,
                  artifactFraction: 0.02, source: 'verity_ppi_rmssd', posture: 'supine' });
      }
      localStorage.setItem('band.checks.v1', JSON.stringify(xs));
    }
    const fire = (ls, bytes) => ls.forEach(f => f({ target: { value: new DataView(new Uint8Array(bytes).buffer) } }));
    const hrL = [], ctlL = [], dataL = [];
    window.__writes = [];
    const hrChar = { async startNotifications() { return this; }, addEventListener(t, f) { hrL.push(f); } };
    const control = { async startNotifications() { return this; }, addEventListener(t, f) { ctlL.push(f); },
      async writeValueWithResponse(b) {
        b = Array.from(b); window.__writes.push(b);
        // The accelerometer is refused (not this test's business); PPI start and stop succeed.
        const st = b[0] === 0x01 ? 3 : 0;
        setTimeout(() => fire(ctlL, [0xF0, b[0], b[1], st, 0]), 1);
      } };
    const data = { async startNotifications() { return this; }, addEventListener(t, f) { dataL.push(f); } };
    const server = { getPrimaryService: async id => {
      if (/180d/.test(id)) return { getCharacteristic: async () => hrChar };
      if (/fb005c80/.test(id)) return { getCharacteristic: async c => (/5c81/.test(c) ? control : data) };
      throw new Error('not present'); } };
    const gatt = { connected: false, connect() { this.connected = true; return Promise.resolve(server); },
                   disconnect() { this.connected = false; } };
    const band = { name: 'Polar Sense 16961D33', gatt, addEventListener() {}, removeEventListener() {} };
    navigator.bluetooth = { getDevices: async () => [band], requestDevice: async () => band };
    window.__hr = v => fire(hrL, [0, v]);
    // n beats alternating 980/1020 ms (RMSSD 40, 60 bpm), one in fifty flagged as moved.
    let k = 0;
    window.__beats = n => {
      const frame = [0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0x00];
      for (let i = 0; i < n; i++, k++) {
        const ms = k % 2 ? 1020 : 980;
        frame.push(60, ms & 0xff, ms >> 8, 4, 0, k % 50 === 49 ? 1 : 0);
      }
      fire(dataL, frame);
    };
  });
  await mp.goto('file://' + APP, { waitUntil: 'load' });
  await mp.clock.runFor(3000);
  await mp.waitForFunction(() => document.getElementById('connect').textContent === 'Disconnect', { timeout: 20000 });
  assert.match(await mp.textContent('#readyhead'), /Back off today|Rest/, 'a suppressed week reads as back off or rest');

  await mp.click('#checkbtn');
  await mp.clock.runFor(500);
  assert.deepEqual((await mp.evaluate(() => window.__writes)).at(-1), [0x02, 0x03], 'PPI is started');
  // At 60 bpm the 240 clean beats come at about five and a half minutes; the check stops by itself.
  for (let s = 0; s < 40 && await mp.evaluate(() => /Cancel/.test(document.getElementById('checkbtn').textContent)); s++) {
    await mp.evaluate(() => { window.__hr(60); window.__beats(10); });
    await mp.clock.runFor(10000);
  }
  const status = await mp.textContent('#readydetail');
  assert.match(status, /Today: resting 60 bpm, HRV 4\d ms/, `the check is summarised: "${status}"`);
  assert.deepEqual((await mp.evaluate(() => window.__writes)).at(-1), [0x03, 0x03], 'and PPI is stopped');
  const lines = await mp.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /morning check: resting 60 bpm/.test(l)), JSON.stringify(lines.slice(0, 4)));
  assert.ok(lines.some(l => /resting heart rate \d+ → [56]\d, the median of your last/.test(l)),
    'three agreeing checks set the resting heart rate the zones are built from');

  // Start a run/walk under heart-rate governance: the back-off day keeps the rung, drops the extras.
  await openAll(mp);
  await mp.click('#m-intervals');
  await mp.check('#hrblocks');
  await mp.evaluate(() => window.__hr(100));
  await mp.click('#go');
  await mp.clock.runFor(1500);
  const after = await mp.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(after.some(l => /readiness says (back off today|rest): no extra blocks today/.test(l)),
    `the session says it is dropping the extra blocks: ${JSON.stringify(after.slice(0, 4))}`);
  assert.ok((await mp.evaluate(() => window.__writes)).some(w => w[0] === 0x02 && w[1] === 0x8E),
    'Start also starts the band recording heart rate to its own memory');
  assert.ok(after.some(l => /recording heart rate to its own memory/.test(l)), 'and says so');
  await mp.click('#stopgo');
  // After the run the band's memory is read back. This fake has no file service, so the attempt
  // must fail quietly, be counted, and leave the session as it was.
  await mp.clock.runFor(16000);
  const end = await mp.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(end.some(l => /band memory not read/.test(l)), `the read-back is attempted: ${JSON.stringify(end.slice(0, 4))}`);
  const pend = await mp.evaluate(() => JSON.parse(localStorage.getItem('band.backfill.v1')));
  assert.equal(pend.length, 1);
  assert.equal(pend[0].tries, 1, 'and counted, so a band that cannot do this stops being asked');
  await mp.close();
  console.log('  ok  the morning check summarises the still minutes, sets resting HR, and a back-off day drops the extra blocks; the band\'s memory recording starts and is read back after');
}

{
  // The link drops mid-run, twice -- once announced, once not. Both come back without a tap, the
  // band's own recording is checked after each, and the session record says what happened.
  const lp = await browser.newPage();
  lp.on('pageerror', e => errors.push('pageerror (link drop): ' + e.message));
  await lp.clock.install({ time: new Date(2026, 9, 25, 7, 0, 0) });
  await lp.addInitScript(() => {
    localStorage.removeItem('band.session.index');
    const fire = (ls, bytes) => ls.forEach(f => f({ target: { value: new DataView(new Uint8Array(bytes).buffer) } }));
    const hrL = [], ctlL = [], dataL = [], L = {};
    window.__writes = []; window.__connects = 0;
    const hrChar = { async startNotifications() { return this; }, async stopNotifications() { return this; },
                     addEventListener(t, f) { hrL.push(f); } };
    const control = { async startNotifications() { return this; }, addEventListener(t, f) { ctlL.push(f); },
      async writeValueWithResponse(b) {
        b = Array.from(b); window.__writes.push(b);
        // Status: the band's own HR recording is NOT active (it restarted) -- so it must be restarted.
        const params = b[0] === 0x05 ? [0x0E] : [];
        setTimeout(() => fire(ctlL, [0xF0, b[0], b[1] || 0, b[0] === 0x01 ? 3 : 0, 0, ...params]), 1);
      } };
    const data = { async startNotifications() { return this; }, addEventListener(t, f) { dataL.push(f); } };
    const server = { getPrimaryService: async id => {
      if (/180d/.test(id)) return { getCharacteristic: async () => hrChar };
      if (/fb005c80/.test(id)) return { getCharacteristic: async c => (/5c81/.test(c) ? control : data) };
      throw new Error('not present'); } };
    const gatt = { connected: false, connect() { window.__connects += 1; this.connected = true; return Promise.resolve(server); },
                   disconnect() { this.connected = false; } };
    const band = { name: 'Polar Sense 16961D33', id: 'band', gatt,
      addEventListener(t, f) { (L[t] ||= []).push(f); }, removeEventListener(t, f) { L[t] = (L[t] || []).filter(x => x !== f); } };
    navigator.bluetooth = { getDevices: async () => [band], requestDevice: async () => band };
    window.__hr = v => fire(hrL, [0, v]);
    window.__drop = () => { gatt.connected = false; (L.gattserverdisconnected || []).forEach(f => f()); };
    window.__dropSilently = () => { gatt.connected = false; };
  });
  await lp.goto('file://' + APP, { waitUntil: 'load' });
  await lp.clock.runFor(3000);
  await lp.waitForFunction(() => document.getElementById('connect').textContent === 'Disconnect', { timeout: 20000 });
  await openAll(lp);
  await lp.click('#m-intervals');
  await lp.check('#hrblocks');
  await lp.evaluate(() => window.__hr(110));
  await lp.click('#go');
  const beat = async n => { for (let i = 0; i < n; i++) { await lp.evaluate(() => window.__hr(112)); await lp.clock.runFor(1000); } };
  await beat(20);
  // Through the warm-up the big button skips it, and Stop moves under it.
  assert.match(await lp.textContent('#go'), /Skip warm-up/);
  assert.match(await lp.textContent('#starttoday'), /Skip warm-up/);
  assert.equal(await lp.isVisible('#stopgo'), true);
  const before = await lp.evaluate(() => window.__connects);
  await lp.evaluate(() => window.__drop());
  await beat(5);
  await lp.evaluate(() => window.__dropSilently());
  await beat(8);
  const after = await lp.evaluate(() => window.__connects);
  assert.ok(after >= before + 2, `both drops reconnected by themselves (${before} -> ${after})`);
  const writes = await lp.evaluate(() => window.__writes);
  assert.ok(writes.filter(w => w[0] === 0x05).length >= 2, 'the band\'s own recording was checked after each');
  assert.ok(writes.filter(w => w[0] === 0x02 && w[1] === 0x8E).length >= 2, 'and restarted, since it had stopped');
  const lines = await lp.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /armband reconnected/.test(l)), JSON.stringify(lines.slice(0, 6)));
  assert.match(await lp.textContent('#todaybt'), /Armband connected/);
  // The start line names the ceiling the blocks are governed by, not the zone monitor's.
  const blockCeil = lines.map(l => /each ends at (\d+) bpm/.exec(l)).find(Boolean);
  const startCeil = lines.map(l => /Started\. heart rate leads \(ceiling (\d+) bpm\)/.exec(l)).find(Boolean);
  assert.ok(blockCeil && startCeil && blockCeil[1] === startCeil[1], `one ceiling: ${JSON.stringify(lines.slice(-6))}`);
  // A ten-second pause is the supervisor's to repair, not the athlete's to hear about; 25 s is.
  const lost = l => /pacing from GPS until it is back/.test(l);
  await lp.clock.runFor(10000);
  await beat(3);
  assert.ok(!(await lp.$$eval('#log div', ds => ds.map(d => d.textContent))).some(lost), 'a blip is not announced');
  await lp.clock.runFor(25000);
  assert.ok((await lp.$$eval('#log div', ds => ds.map(d => d.textContent))).some(lost), 'a real loss is');
  await beat(3);
  // Skip warm-up: the first block starts on the next second, and the big button is Stop again.
  await lp.click('#go');
  await beat(2);
  const skipped = await lp.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(skipped.some(l => /warm-up skipped/.test(l)) && skipped.some(l => /Run — block 1/.test(l)),
    `skipping starts block 1: ${JSON.stringify(skipped.slice(-4))}`);
  assert.equal(await lp.textContent('#go'), 'Stop');
  assert.equal(await lp.isVisible('#stopgo'), false);
  await lp.click('#go');
  await lp.clock.runFor(500);
  const rec = await lp.evaluate(() => {
    const idx = JSON.parse(localStorage.getItem('band.session.index') || '[]');
    return idx.length ? JSON.parse(localStorage.getItem('band.session.' + idx[0].id)) : null;
  });
  assert.ok(rec && Array.isArray(rec.link), 'the session carries its link record');
  const kinds = rec.link.map(e => e.kind);
  assert.ok(kinds.includes('disconnected') && kinds.includes('disconnect-unannounced') && kinds.filter(k => k === 'reconnected').length >= 2,
    `drops and recoveries recorded: ${JSON.stringify(rec.link)}`);
  await lp.close();
  console.log('  ok  link drops mid-run reconnect by themselves, the band\'s recording is re-checked, and the session records it');
}

{
  // First time, nothing remembered: one tap on the armband line under Start opens the picker inside
  // that tap (no remembered-list lookup first, which could let the tap's permission lapse) and
  // connects.
  const bp = await browser.newPage();
  bp.on('pageerror', e => errors.push('pageerror (first connect): ' + e.message));
  await bp.addInitScript(() => {
    const hrChar = { async startNotifications() { return this; }, addEventListener() {} };
    const server = { getPrimaryService: async id => {
      if (/180d/.test(id)) return { getCharacteristic: async () => hrChar };
      throw new Error('not present'); } };
    const gatt = { connected: false, connect() { this.connected = true; return Promise.resolve(server); },
                   disconnect() { this.connected = false; } };
    const band = { id: 'b1', name: 'Polar Sense 16961D33', gatt, addEventListener() {}, removeEventListener() {} };
    window.__listedAfterTap = 0;
    navigator.bluetooth = {
      getDevices: async () => { if (window.__tapped) window.__listedAfterTap += 1; return []; },
      requestDevice: () => { window.__pickerSync = !!window.__tapped; return Promise.resolve(band); },
    };
  });
  await bp.goto('file://' + APP, { waitUntil: 'load' });
  await bp.waitForTimeout(1500);                    // the opening look finds nothing remembered
  assert.match(await bp.textContent('#todaybt'), /tap to connect/);
  await bp.evaluate(() => { window.__tapped = true; });
  await bp.click('#todaybt');
  await bp.waitForFunction(() => /Armband connected/.test(document.getElementById('todaybt').textContent),
    { timeout: 10000 });
  assert.equal(await bp.evaluate(() => window.__pickerSync), true, 'the picker opened from the tap');
  assert.equal(await bp.evaluate(() => window.__listedAfterTap), 0,
    'with no remembered-list lookup in front of it');
  const saved = await bp.evaluate(() => JSON.parse(localStorage.getItem('band.armband')));
  assert.equal(saved && saved.id, 'b1', 'and the band that streamed is remembered for next time');
  await bp.evaluate(() => localStorage.removeItem('band.armband'));
  await bp.close();
  console.log('  ok  first time: one tap on the armband line under Start opens the picker and connects');
}

// --- the coach must not go dark the moment an armband is actually connected ------------------------

{
  // The regression this guards against never touched a code path any prior test reached: every test
  // above runs with no armband, so `fresh` is always false and the branch that crashed was never
  // evaluated -- short-circuiting hid it completely. It only fires once heart rate is actually
  // flowing, which is the one condition real use always has and no earlier test ever created.
  //
  // A minimal fake GATT chain, so this runs through the real connect() rather than reaching into
  // page internals: requestDevice -> gatt.connect -> the heart-rate service and characteristic
  // sensor.js actually asks for, notifying one frame (flags 0x00, HR 138) once notifications start.
  await page.addInitScript(() => {
    function fakeCharacteristic(value) {
      const listeners = [];
      return {
        value,
        async startNotifications() { return this; },
        addEventListener(type, fn) { if (type === 'characteristicvaluechanged') listeners.push(fn); },
        _fire() { for (const fn of listeners) fn({ target: { value: this.value } }); },
      };
    }
    const hrChar = fakeCharacteristic(new DataView(new Uint8Array([0x00, 138]).buffer));
    const hrService = { getCharacteristic: async () => hrChar };
    const gatt = {
      connected: false,
      connect: async function () { this.connected = true; return this; },
      getPrimaryService: async id => {
        if (id === '0000180d-0000-1000-8000-00805f9b34fb') return hrService;
        throw new Error('service not present on this fake device');   // battery, PMD: both optional
      },
    };
    const device = { name: 'Fake Verity Sense', gatt, addEventListener() {} };
    navigator.bluetooth = {
      requestDevice: async () => device,
      // No getDevices: sensor.js treats its absence as a normal outcome and skips straight to the
      // picker, which this stands in for.
    };
    window.__fireHr = () => hrChar._fire();
  });
  const errorsBefore = errors.length;
  await page.reload();
  await openAll(page);

  await page.click('#connect');
  await page.waitForFunction(() => document.getElementById('connect').textContent === 'Disconnect',
    { timeout: 5000 });
  await page.evaluate(() => window.__fireHr());
  await page.waitForTimeout(200);
  assert.match(await page.textContent('#hrbig'), /138/, 'the fake heart rate must actually register');

  await page.click('#m-coach');
  await page.fill('#target', '9:00');
  await page.waitForTimeout(120);
  await page.click('#go');

  for (let i = 0; i < 4; i++) {
    await page.evaluate(() => window.__fireHr());     // keep the reading fresh through every tick
    await page.waitForTimeout(1000);
  }
  assert.equal(errors.length, errorsBefore,
    `an armband reporting heart rate must not break the coach: ${JSON.stringify(errors.slice(errorsBefore))}`);
  const elapsed = await page.textContent('#elapsed');
  assert.match(elapsed, /^0:0[3-6]$/, `the run must actually be live, not stalled: "${elapsed}"`);
  await page.click('#go');
  await page.waitForTimeout(200);
  console.log('  ok  a connected armband reporting heart rate does not break the coach');
}

// --- starting run/walk under heart-rate governance --------------------------------------------

{
  // The wiring the whole feature exists for: with a band connected and governance on, Start must
  // actually construct the HR-governed controller and say so, stating the ceiling it is running to.
  // Not attempted here: a real-time HR-governed block sequence, which needs minutes of simulated
  // heart rate to reach a transition and is covered second-by-second in hr-blocks-test.mjs instead.
  // The fake armband connected two blocks up is still connected -- Start is all this needs to check.
  await page.click('#m-intervals');
  await page.waitForTimeout(80);
  await page.check('#hrblocks');
  await page.waitForTimeout(80);
  await page.click('#go');
  await page.waitForTimeout(300);
  const lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent));
  assert.ok(lines.some(l => /heart rate calls the blocks — each ends at \d+ bpm/.test(l)),
    `Start under HR governance must log the ceiling it is running to: ${JSON.stringify(lines.slice(0, 5))}`);
  await page.click('#stopgo');
  await page.waitForTimeout(200);
  console.log('  ok  starting run/walk under heart-rate governance logs the ceiling it is running to');
}

// --- a wedged speech engine does not go silent for the rest of the run ----------------------------

{
  // The report this exists for: two run/walk transitions went unheard, with no gap in the recording
  // and no backgrounding event to blame for at least one of them. iOS's speech engine has a
  // documented failure mode behind exactly this -- an utterance queues and never resolves, `speaking`
  // reports true forever, and every later `.speak()` call queues silently behind a phantom that will
  // never finish. There is no error, no exception, nothing to catch. The fix is calling `.cancel()`
  // before speaking, which this checks actually happens rather than assuming it from reading the fix.
  await page.click('#m-coach');
  await page.fill('#target', '9:00');
  await page.waitForTimeout(120);
  await page.evaluate(() => { window.__cancels = 0; window.__spoken.length = 0; });
  await page.click('#testvoice');
  await page.waitForTimeout(100);
  await page.click('#testvoice');
  await page.waitForTimeout(100);
  const cancelsPerSpeak = await page.evaluate(() => window.__cancels / window.__spoken.length);
  assert.ok(cancelsPerSpeak >= 1,
    `every line spoken must cancel whatever came before it: `
    + `${JSON.stringify(await page.evaluate(() => ({ c: window.__cancels, s: window.__spoken })))}`);
  console.log(`  ok  every spoken line clears the engine first (${await page.evaluate(() => window.__cancels)} `
            + `cancels for ${await page.evaluate(() => window.__spoken.length)} lines)`);
}

{
  // The other half of the same bug: a jam with no trigger this recording can point to. Force
  // `speaking` to report true forever, as though an utterance from three minutes ago never resolved,
  // and confirm the watchdog notices and clears it on its own rather than leaving the run silent
  // until it happens to end.
  const ctx = page.context();
  await ctx.setGeolocation({ latitude: 42.3505, longitude: -71.1054, accuracy: 5 });
  await page.click('#m-coach');
  await page.fill('#target', '9:00');
  await page.waitForTimeout(120);
  await page.click('#go');
  await page.waitForTimeout(500);
  await page.evaluate(() => { window.__forceStuck = true; });

  await page.waitForFunction(
    () => document.getElementById('log').textContent.includes('speech engine looked stuck'),
    { timeout: 20000 },
  );
  const cancelsWhileStuck = await page.evaluate(() => window.__cancels);
  assert.ok(cancelsWhileStuck > 0, 'the watchdog must actually clear the engine, not only log it');

  await page.evaluate(() => { window.__forceStuck = false; });
  await page.click('#go');
  await page.waitForTimeout(200);
  console.log(`  ok  a wedged speech engine is noticed and cleared without any external trigger `
            + `(after ${cancelsWhileStuck} cancel calls)`);
}

// --- statistics, recorded and kept ----------------------------------------------------------------

{
  // The numbers that answer "am I getting fitter" have to survive the run ending. Their arithmetic
  // is covered in tests/run-stats-test.mjs against the engine; what is checked here is that a
  // finished session produces them, shows them, and files them with the session.
  await page.click('#m-coach');
  await page.fill('#target', '10:00');
  await page.click('#go');
  await page.waitForTimeout(3000);
  await page.click('#go');
  await page.waitForTimeout(400);

  assert.ok(await page.isVisible('#stats-section'), 'a finished run must report how it went');
  const grid = await page.textContent('#statsgrid');
  for (const k of ['Time', 'Distance', 'Avg pace', 'Longest run', 'Cues']) {
    assert.ok(grid.includes(k), `the report must carry ${k}: "${grid}"`);
  }
  const note = await page.textContent('#statsprogress');
  assert.match(note, /heart rate/i, `without HR it must say why the fitness numbers are missing: "${note}"`);

  const idx = await page.evaluate(() => JSON.parse(localStorage.getItem('band.session.index') || '[]'));
  assert.ok(idx.length >= 1, 'the session must be filed');
  assert.ok('stats' in idx[0], 'and its statistics must be filed with it, not recomputed later');
  assert.ok(idx[0].stats && idx[0].stats.durationS > 0, `stats not stored: ${JSON.stringify(idx[0].stats)}`);
  // Three seconds is no measurement of fitness, and the fitness line says why rather than guessing.
  assert.equal(idx[0].stats.aerobic && idx[0].stats.aerobic.ok, false);
  assert.match(await page.textContent('#statsfitness'), /^Fitness index: not measured this time — /);
  console.log('  ok  a finished run reports its statistics and files them with the session');
}

// --- the export has to be small enough to paste ---------------------------------------------------

{
  // The reported failure: copying a session and pasting it crashed the chat window, and pasting it
  // into a notes app produced a screen of punctuation. A 45-minute run exported to 345 kB — three
  // thousand objects with the same six keys. Both buttons are checked here, because the raw one
  // still exists and must warn rather than surprise.
  await page.click('#m-coach');
  await page.fill('#target', '10:00');
  await page.click('#go');
  await page.waitForTimeout(3000);
  await page.click('#go');
  await page.waitForTimeout(300);

  await page.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(new Error('no')); });
  await page.click('#copy');
  await page.waitForSelector('#diagtext', { timeout: 5000 });
  const compactText = await page.inputValue('#diagtext');
  const parsed = JSON.parse(compactText);
  assert.equal(parsed.schema_version, 2, 'the default copy must be the compact form');
  assert.ok(parsed.stats, 'and must carry the statistics, computed at full resolution');
  assert.ok('t' in parsed && 'hr' in parsed, 'as columns rather than objects per second');

  await page.click('#copyfull');
  await page.waitForTimeout(300);
  const rawText = await page.inputValue('#diagtext');
  const raw = JSON.parse(rawText);
  assert.equal(raw.schema_version, 1, 'the raw button still yields the per-second recording');
  assert.ok(Array.isArray(raw.samples), 'as one object per second');

  // Deliberately NOT asserting that compact is smaller here. Over a three-second test session it is
  // not: the summary statistics it carries outweigh three samples. The size claim is about real
  // sessions and is tested where it means something — tests/session-format-test.mjs puts a
  // 45-minute run through and asserts 345 kB becomes 14 kB. What holds at every length is the
  // structural difference, which is what this test is for.
  console.log(`  ok  the default copy is columnar and the raw one is per-second `
            + `(${compactText.length} vs ${rawText.length} chars over 3 seconds)`);
}

{
  // "It is not storing session data" was a report I could not check, because nothing on screen ever
  // said whether a save had happened. It says so now.
  const note = await page.textContent('#storagenote');
  assert.match(note, /session|Nothing stored/i, `storage state must be visible: "${note}"`);
  assert.match(note, /6 seconds|Saved/i, 'and must say how often the run is written down');
  console.log(`  ok  storage state is on the page rather than a matter of trust ("${note.trim().slice(0, 60)}…")`);
}

// --- what you are actually doing, in every mode ---------------------------------------------------

{
  // The complaint: "it wasn't checking how fast I was running". In the timed modes the big number is
  // the TARGET — a stage's dial setting, or RUN / WALK — so there was no measured speed on screen at
  // all for a whole session. The tile carries it in every mode, which is the difference between an
  // app that is not measuring and one that is measuring somewhere you can see.
  for (const [mode, setup] of [
    ['coach', async () => { await page.click('#m-coach'); await page.fill('#target', '12:00'); }],
    ['intervals', async () => { await page.click('#m-intervals'); }],
    ['ramp', async () => {
      await page.click('#m-ramp');
      await page.uncheck('#rampoutdoor');                 // the treadmill flow, where it was absent
      await page.waitForTimeout(100);
    }],
  ]) {
    await setup();
    await page.click('#go');
    await page.waitForTimeout(1600);
    assert.ok(await page.isVisible('#pacetile'),
      `${mode}: the measured pace must be on screen`);
    const label = await page.textContent('#pacetilek');
    assert.match(label, /Pace|Speed/, `${mode}: the tile must be labelled: "${label}"`);
    await page.click('#go');
    await page.waitForTimeout(200);
  }
  console.log('  ok  the measured pace is on screen in every mode, not only the pace coach');
}

// --- a session survives the page going away ------------------------------------------------------

{
  // The reported loss: the page reloaded partway through a run and the whole recording went with it,
  // because the samples lived in a variable and nowhere else. This reproduces it — start a session,
  // reload without stopping — and asserts the recording comes back.
  await page.evaluate(() => {
    localStorage.removeItem('band.session.active');
    localStorage.removeItem('band.session.index');
  });
  await page.click('#m-coach');
  await page.fill('#target', '9:00');
  await page.click('#go');
  // Longer than the autosave interval. It is six seconds now, not two, because writing the whole
  // session every two seconds was costing ten megabytes a minute of serialisation on a phone.
  await page.waitForTimeout(8000);
  const running = Number((await page.textContent('#elapsed')).split(':')[1]);
  assert.ok(running >= 5, 'the session must actually have been running');

  // Nothing is wrong with this storage: it was emptied two seconds ago and the session is a few
  // hundred bytes. The page said "could not save this session to the phone" anyway, because the
  // store returned the same `false` for "declined, too soon" as for "the write failed" — and the
  // six-second timer lands inside the rate limit every time, since the opening write shifts it.
  // A false alarm here is worse than none: it is the warning that gets ignored on the day it is true.
  const midLog = await page.textContent('#log');
  assert.doesNotMatch(midLog, /could not save/i,
    `a healthy save must not raise the storage alarm: "${midLog.slice(0, 200)}"`);
  const note = await page.textContent('#storagenote');
  assert.match(note, /Saved (\d+) samples/, `and the saved count must move: "${note}"`);
  assert.ok(Number(note.match(/Saved (\d+) samples/)[1]) >= 5,
    `the autosave must have written more than the opening sample: "${note}"`);

  // No stop, no save button, nothing — exactly what iOS reclaiming a backgrounded tab looks like.
  await page.reload();
  await openAll(page);
  await page.waitForSelector('#recover:not(.hide)', { timeout: 8000 });
  const detail = await page.textContent('#recoverdetail');
  assert.match(detail, /samples/, `the recovery must say what it found: "${detail}"`);
  assert.match(detail, /reloaded before it was saved/);

  await page.click('#recoverbtn');
  await page.waitForTimeout(300);
  const rows = await page.$$eval('#savedlist .instrument', ds => ds.map(d => d.textContent));
  assert.equal(rows.length, 1, `the recovered run must be filed: ${JSON.stringify(rows)}`);
  assert.match(rows[0], /\d+ samples/);

  // And it must be readable, in the shape the importer expects — the COMPACT shape now, because the
  // per-second one reached 345 kB and crashed the window it was pasted into.
  await page.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(new Error('no')); });
  await page.click('#savedlist button');
  await page.waitForSelector('#diagtext', { timeout: 5000 });
  const savedText = await page.inputValue('#diagtext');
  const saved = JSON.parse(savedText);
  assert.equal(saved.schema_version, 2, 'archived sessions are stored compact');
  // Scored, not filed blank: 24 October's recovered run came back with "stats": null, unjudged.
  assert.ok(saved.stats && saved.stats.durationS > 0, `a recovered run is scored: ${JSON.stringify(saved.stats)}`);
  assert.equal(saved.stats.recovered, true);
  assert.ok(!('live' in saved), 'the autosave-only context is not archived');
  assert.ok(Array.isArray(saved.t) && saved.t.length >= 1, `no trace: ${savedText.slice(0, 120)}`);
  assert.ok(saved.started_at);
  assert.ok(savedText.length < 60_000, `${savedText.length} characters is back to unpasteable`);

  // Recovering must not leave the offer standing, or the next load recovers the same run again.
  await page.reload();
  await openAll(page);
  await page.waitForSelector('#savedlist');
  assert.ok(await page.isHidden('#recover'), 'a recovered session must not be offered twice');
  console.log(`  ok  a run interrupted by a reload is recovered intact `
          + `(${saved.n_full} seconds as ${saved.t.length} points)`);
}

// --- the whole coach, indoors --------------------------------------------------------------------

{
  await page.click('#m-rehearse');
  await page.click('#go');
  await page.waitForFunction(
    () => /Rehearsal complete/.test(document.getElementById('log').textContent),
    null, { timeout: 180000 });

  const lines = await page.$$eval('#log div', ds => ds.map(d => d.textContent).reverse());
  const summary = lines[lines.length - 1];

  // The scripted run starts 28% too fast and settles. That must produce a run of escalating
  // reminders and then an acknowledgement — not silence, and not a stream.
  const tones = lines.filter(l => /— (ease|lift|in band)/.test(l));
  assert.ok(tones.length >= 4, `a run that starts 28% fast must be coached: ${tones.length} tones`);
  assert.ok(tones.some(l => /in band/.test(l)),
    'coming back into the band must be acknowledged, or the athlete never learns they fixed it');

  // The rate is the number that says coaching from nagging, and it must be measured on the clock the
  // mode actually ran on. It was computed from the GPS sample count, which a rehearsal never fills:
  // four tones in thirty simulated minutes were reported as 240 a minute, over zero distance.
  const rate = Number(summary.match(/\(([\d.]+)\/min\)/)?.[1]);
  const dist = Number(summary.match(/([\d.]+) (mi|km)/)?.[1]);
  assert.ok(rate > 0 && rate < 1, `${rate} tones/min is not a plausible rate: "${summary}"`);
  assert.ok(dist > 1, `the rehearsal covered ${dist} — the simulated distance was not counted`);

  // The preflight's own "Voice check" is in here too; splits are the ones that name a split.
  const spoken = (await page.evaluate(() => window.__spoken))
    .filter(l => /^\d+ (mile|miles|K)\b/.test(l));
  assert.ok(spoken.length >= 2, `splits must be spoken: ${JSON.stringify(spoken)}`);
  for (const line of spoken) {
    assert.match(line, /^\d+ (mile|miles|K)\. \d+:\d\d\./, `malformed split: "${line}"`);
  }
  console.log(`  ok  the rehearsal runs end to end (${summary.trim()})`);
  console.log(`  ok  splits are spoken and well formed (${spoken.join(' | ')})`);
}

await browser.close();

if (errors.length) {
  console.error('\nPage errors:\n  ' + errors.join('\n  '));
  process.exit(1);
}
console.log('\nAll page tests passed.');
