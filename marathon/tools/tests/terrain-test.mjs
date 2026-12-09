// Grade from a terrain model, and the cues that come from it.

import assert from 'node:assert/strict';
import { TerrainGrid, GradeTrack, HillCues, elevationUrl, TerrainDefaults } from '../terrain.js';

const tick = () => new Promise(r => setTimeout(r, 0));

/** A fake API whose world is a plane: elevation = f(lat, lon). Counts requests. */
function fakeApi(f) {
  const api = { calls: 0, urls: [] };
  api.fetchJson = async url => {
    api.calls += 1; api.urls.push(url);
    const q = new URL(url).searchParams;
    const la = q.get('latitude').split(',').map(Number), lo = q.get('longitude').split(',').map(Number);
    assert.ok(la.length <= 100, 'the API takes at most 100 points per request');
    return { elevation: la.map((x, i) => f(x, lo[i])) };
  };
  return api;
}

/** A street running north from (42.325, -71.0569), `m` metres along it. */
const north = (m) => [42.325 + m / 111195, -71.0569];

{
  // A 5% climb northwards: 5 m per 100 m. The grade must read 5%, measured over 100 m of travel.
  const api = fakeApi((lat) => (lat - 42.325) * 111195 * 0.05);
  const grid = new TerrainGrid({ fetchJson: api.fetchJson });
  grid.ensure(...north(0));
  await tick(); await tick();
  const g = new GradeTrack();
  for (let m = 0; m <= 300; m += 5) { grid.ensure(...north(m)); g.add(m, grid.elevationAt(...north(m))); }
  assert.ok(Math.abs(g.grade - 0.05) < 0.002, `a 5% road reads 5%: ${g.grade}`);
  console.log(`  ok  a 5% climb reads ${(g.grade * 100).toFixed(1)}% from the terrain grid (${api.calls} request(s))`);
}

{
  // Requests are for grid corners, never the runner's own position, and one per ~900 m block.
  const api = fakeApi(() => 7);
  const grid = new TerrainGrid({ fetchJson: api.fetchJson });
  for (let m = 0; m < 600; m += 3) grid.ensure(42.32537 + m / 111195, -71.05612);
  await tick(); await tick();
  const q = new URL(api.urls[0]).searchParams;
  const lats = q.get('latitude').split(',').map(Number);
  assert.ok(lats.every(x => Math.abs(x / TerrainDefaults.cellLatDeg - Math.round(x / TerrainDefaults.cellLatDeg)) < 1e-6),
    'only grid points leave the phone');
  assert.ok(api.calls <= 4, `a 600 m stretch is a handful of requests, not one per fix: ${api.calls}`);
  console.log(`  ok  only ~110 m grid corners are requested, ${api.calls} request(s) for 600 m`);
}

{
  // Cached: a second session over the same ground makes no request at all.
  const store = new Map();
  const st = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, v) };
  const a = fakeApi(() => 12);
  const g1 = new TerrainGrid({ fetchJson: a.fetchJson, store: st });
  g1.ensure(...north(0)); await tick(); await tick();
  const b = fakeApi(() => 99);
  const g2 = new TerrainGrid({ fetchJson: b.fetchJson, store: st });
  g2.ensure(...north(0));
  assert.equal(b.calls, 0, 'a cached block is not fetched again');
  assert.equal(Math.round(g2.elevationAt(...north(0))), 12);
  console.log('  ok  terrain is cached on the phone: a repeat route makes no request');
}

{
  // No signal: nothing throws, the grade is null (unknown), not 0 (flat), and the block is not
  // re-requested every second.
  let calls = 0, now = 0;
  const grid = new TerrainGrid({ fetchJson: async () => { calls += 1; throw new Error('offline'); },
                                 now: () => now });
  for (let i = 0; i < 30; i++) { grid.ensure(...north(i)); await tick(); now += 1000; }
  assert.equal(grid.elevationAt(...north(0)), null);
  assert.ok(calls <= 1, `a failed block is left alone for a minute: ${calls} calls in 30 s`);
  const g = new GradeTrack();
  g.add(0, null); g.add(100, null);
  assert.equal(g.grade, null, 'no elevations means no grade, not a flat one');
  console.log('  ok  offline: no throw, grade unknown rather than zero, no request storm');
}

{
  // The 6 October loop, from its real terrain profile: 4-10 m over 2.75 km. The GPS grade on that
  // run read >= 3% a third of the time. The terrain grade must not call any of it a hill.
  const profile = [[0, 8], [122, 6], [216, 5], [324, 6], [443, 8], [581, 5], [693, 8], [867, 10],
                   [1028, 5], [1129, 5], [1283, 7], [1401, 7], [1508, 7], [1619, 8], [1715, 5],
                   [1849, 8], [1965, 10], [2094, 5], [2216, 6], [2324, 8], [2422, 5], [2522, 5],
                   [2623, 7], [2723, 8]];
  const elev = d => {
    for (let i = 1; i < profile.length; i++) {
      if (d <= profile[i][0]) {
        const [d0, e0] = profile[i - 1], [d1, e1] = profile[i];
        return e0 + (e1 - e0) * (d - d0) / (d1 - d0);
      }
    }
    return profile[profile.length - 1][1];
  };
  const g = new GradeTrack(), cues = new HillCues();
  let maxAbs = 0, said = 0;
  for (let d = 0; d <= 2720; d += 3) {
    g.add(d, elev(d));
    if (g.grade != null) maxAbs = Math.max(maxAbs, Math.abs(g.grade));
    if (cues.update(g.grade)) said += 1;
  }
  assert.ok(maxAbs < 0.05, `a flat loop never reads as a climb: max |grade| ${(maxAbs * 100).toFixed(1)}%`);
  assert.equal(said, 0, 'and no hill is announced on it');
  console.log(`  ok  the 6 Oct loop reads flat from terrain (max ${(maxAbs * 100).toFixed(1)}%), no hill cues`);
}

{
  // Cues: once per climb and once per descent, with hysteresis, and only while running.
  const c = new HillCues();
  const seq = [0, 0.02, 0.055, 0.06, 0.045, 0.055, 0.01, 0, -0.055, -0.06, -0.04, -0.055, 0];
  const out = seq.map(x => c.update(x)).filter(Boolean).map(x => x.kind);
  assert.deepEqual(out, ['up', 'down'], `one line per hill: ${JSON.stringify(out)}`);
  const w = new HillCues();
  assert.equal(w.update(0.06, { running: false }), null, 'walking up a hill is not coached');
  console.log('  ok  one cue per climb or descent, none for wobble around the threshold or while walking');
}

assert.match(elevationUrl([[42.3, -71.05]]), /^https:\/\/api\.open-meteo\.com\/v1\/elevation\?latitude=42\.30000&longitude=-71\.05000$/);
console.log('\nAll terrain tests passed.');

// --- lidar ---------------------------------------------------------------------------------------

{
  const { LidarPath, repairBridges, PathGrade, BRIDGE_MAX_M } = await import('../terrain.js');

  // Fetched once per 8 m cell, remembered across instances, and "no data" kept as a fact.
  const store = new Map(), asked = [];
  const st = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, v) };
  const world = (lat, lon) => (lon > 0 ? -1000000 : 5 + (lat - 42.33) * 111320 * 0.03);
  const fetchJson = async url => { const q = new URL(url).searchParams; asked.push(url);
    return { value: String(world(Number(q.get('y')), Number(q.get('x')))) }; };
  const lp = new LidarPath({ fetchJson, store: st });
  lp.ensure(42.33, -71.05); lp.ensure(42.33, -71.05);
  await new Promise(r => setTimeout(r, 0));
  assert.equal(asked.length, 1, 'one request per cell');
  assert.ok(Math.abs(lp.elevationAt(42.33, -71.05) - 5) < 0.2);
  const again = new LidarPath({ fetchJson, store: st });
  again.ensure(42.33, -71.05);
  assert.equal(asked.length, 1, 'remembered on the phone');
  assert.equal(lp.status().answered, 1);
  // "No data" (9 December: a whole run with no grade, and nothing said why) is NOT kept: not on the
  // phone, and asked again once the retry wait has passed -- the service says it when it is busy.
  let clock = 0;
  const nd = new LidarPath({ fetchJson, store: st, now: () => clock });
  nd.ensure(10, 10); await new Promise(r => setTimeout(r, 0));
  assert.equal(nd.elevationAt(10, 10), null); assert.equal(nd.status().noData, 1);
  assert.ok(![...store.values()].some(v => v.includes('null')), 'no-data not stored');
  nd.ensure(10, 10); await new Promise(r => setTimeout(r, 0));
  assert.equal(nd.status().requests, 1, 'not asked again straight away');
  clock = 61000; nd.ensure(10, 10); await new Promise(r => setTimeout(r, 0));
  assert.equal(nd.status().requests, 2, 'asked again after the wait');
  // A no-data kept by an older version is dropped on load and asked again.
  const oldKey = [...store.keys()][0];
  store.set(oldKey, JSON.stringify({ ...JSON.parse(store.get(oldKey)), '1/1': null }));
  const [bi, bj] = oldKey.replace('lidar.v1.', '').split('/').map(Number);
  const loaded = new LidarPath({ store: st })._block(bi * 12, bj * 12).obj;
  assert.ok(!('1/1' in loaded) && Object.keys(loaded).length >= 1, 'stored no-data dropped on load, the rest kept');
  console.log('  ok  lidar is asked once per 8 m cell and kept on the phone; "no data" is retried, never kept');

  // Bridges: 1 November's overpass, every ~20 m. Road up to 8.3 m, deck removed (the tracks at 2 m,
  // a pier at 8), far edge at 7.2 m, down to 3.9.
  const prof = [[530, 3.7], [571, 4.3], [620, 5.3], [661, 6.2], [701, 7.2], [725, 8.3], [747, 2.0], [775, 5.4],
                [797, 8.0], [825, 2.0], [849, 2.1], [869, 2.2], [892, 7.2], [928, 5.3], [949, 3.9], [972, 4.0]]
    .map(([d, e]) => ({ d, e }));
  const fixed = repairBridges(prof).pts;
  const deck = fixed.filter(p => p.d > 725 && p.d < 892);
  assert.ok(deck.every(p => p.e > 7.1 && p.e < 8.3), `a deck from edge to edge: ${deck.map(p => p.e.toFixed(1))}`);
  assert.deepEqual(fixed.filter(p => p.d >= 892).map(p => p.e), [7.2, 5.3, 3.9, 4.0], 'the real descent stays');
  // An underpass is a real dip (ramps under 10%): not filled.
  const under = [0, 20, 40, 60, 80, 100, 120, 140, 160].map((d, i) => ({ d, e: 10 - 5 * Math.sin(Math.PI * i / 8) }));
  assert.deepEqual(repairBridges(under).pts.map(p => p.e), under.map(p => p.e));
  // A drop with no far edge yet: on the deck, held level, and said so.
  const onDeck = repairBridges(prof.filter(p => p.d <= 825));
  assert.equal(onDeck.open, true);
  assert.ok(onDeck.pts.filter(p => p.d > 725).every(p => p.e === 8.3));
  // A drop with no far edge within BRIDGE_MAX_M is real.
  const cliff = [{ d: 0, e: 10 }, { d: 20, e: 4 }, { d: BRIDGE_MAX_M + 40, e: 4 }];
  assert.equal(repairBridges(cliff).open, false);
  console.log('  ok  a bridge the lidar removed is filled as a deck; an underpass and a real drop are left alone');

  // PathGrade reads elevations when they arrive, not when the point was passed.
  const g = new PathGrade();
  const known = new Map();
  for (let d = 0; d <= 90; d += 15) g.add(d, 42 + d * 1e-5, -71);
  assert.equal(g.grade((la, lo) => known.get(la) ?? null), null, 'nothing known yet');
  for (let d = 0; d <= 90; d += 15) known.set(42 + d * 1e-5, 3 + 0.04 * d);
  assert.ok(Math.abs(g.grade((la) => known.get(la) ?? null) - 0.04) < 1e-9);
  console.log('  ok  path grade is fitted over the last 45 m as lidar answers arrive (4%)');
}

{
  // 5 December: the grade read +1.63% for the last 16 minutes. A request that never answers is
  // given up after timeoutMs, and a grade with no elevation for the last stretch is unknown.
  const { LidarPath } = await import('../terrain.js');
  let calls = 0;
  const hang = () => { calls++; return new Promise(() => {}); };
  const lp = new LidarPath({ fetchJson: hang, timeoutMs: 30, retryAfterMs: 0 });
  lp.ensure(42.33, -71.05); lp.ensure(42.331, -71.05);
  lp.ensure(42.332, -71.05);
  assert.equal(calls, 2, 'two in flight at most');
  await new Promise(r => setTimeout(r, 60));
  assert.equal(lp.status().pending, 0, 'the hung requests are given up');
  lp.ensure(42.332, -71.05);
  assert.equal(calls, 3, 'and the slot is free again');

  const gt = new GradeTrack();
  for (let d = 0; d <= 150; d += 15) gt.add(d, 10 + 0.0163 * d);
  assert.ok(Math.abs(gt.grade - 0.0163) < 1e-9);
  for (let d = 165; d <= 300; d += 15) gt.add(d, null);           // the service stops answering
  assert.equal(gt.grade, null, 'unknown, not +1.63% repeated');
  console.log('  ok  a hung elevation request frees its slot, and a grade with no fresh elevation is unknown');
}
