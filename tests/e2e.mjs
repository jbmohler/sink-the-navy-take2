// End-to-end API test against a running server. Plays a full 3-player game.
// Usage: BASE=http://host:8080 node tests/e2e.mjs
import assert from 'node:assert/strict';

const BASE = process.env.BASE ?? 'http://localhost:8080';

async function call(method, path, body) {
  const res = await fetch(BASE + path, {
    method,
    headers: body ? { 'Content-Type': 'application/json' } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  const data = await res.json().catch(() => ({}));
  return { status: res.status, data };
}
const ok = async (method, path, body) => {
  const r = await call(method, path, body);
  assert.ok(r.status < 300, `${method} ${path} -> ${r.status} ${JSON.stringify(r.data)}`);
  return r.data;
};

/** Reads SSE `state` events into a queue. */
async function sse(code, token) {
  const ctrl = new AbortController();
  const res = await fetch(`${BASE}/api/games/${code}/events?token=${token}`, { signal: ctrl.signal });
  assert.equal(res.headers.get('content-type'), 'text/event-stream');
  const events = [];
  (async () => {
    const dec = new TextDecoder();
    let buf = '';
    try {
      for await (const chunk of res.body) {
        buf += dec.decode(chunk, { stream: true });
        let i;
        while ((i = buf.indexOf('\n\n')) >= 0) {
          const block = buf.slice(0, i);
          buf = buf.slice(i + 2);
          const data = block.split('\n').find((l) => l.startsWith('data: '));
          if (block.includes('event: state') && data) events.push(JSON.parse(data.slice(6)));
        }
      }
    } catch {}
  })();
  return { events, close: () => ctrl.abort() };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const SIZES = { B: 5, C: 4, D: 3, S: 2 };
const row = (start, len) => Array.from({ length: len }, (_, i) => start + i);
const fleets = {
  Alice: { B: row(0, 5), C: row(14, 4), D: row(28, 3), S: row(42, 2) },
  Bob: { B: row(100, 5), C: row(114, 4), D: row(128, 3), S: row(142, 2) },
  Carol: { B: row(0 + 7, 5), C: row(14 + 7, 4), D: row(28 + 7, 3), S: row(42 + 7, 2) },
};
function hitsFor(fleet, cells) {
  const h = { B: 0, C: 0, D: 0, S: 0 };
  for (const c of cells) for (const t of 'BCDS') if (fleet[t].includes(c)) h[t]++;
  return h;
}

// --- static files
{
  const root = await fetch(BASE + '/');
  assert.equal(root.status, 200);
  assert.match(await root.text(), /<div id="app">/);
  const spa = await fetch(BASE + '/g/ABC234');
  assert.match(await spa.text(), /<div id="app">/);
  assert.equal((await fetch(BASE + '/nope.js')).status, 404);
}

// --- lobby
const { code } = await ok('POST', '/api/games', {});
assert.match(code, /^[A-Z2-9]{6}$/);
assert.equal((await call('GET', '/api/games/ZZZZZZ')).status, 404);

const players = {};
for (const name of ['Alice', 'Bob', 'Carol']) {
  players[name] = await ok('POST', `/api/games/${code}/join`, { name });
}
assert.equal((await call('POST', `/api/games/${code}/join`, { name: 'alice' })).status, 409);
assert.equal((await call('POST', `/api/games/${code.toLowerCase()}/join`, { name: 'X'.repeat(21) })).status, 400);

// --- client-chosen token: a retried join gets the same seat back
{
  const { code: c2 } = await ok('POST', '/api/games', {});
  const token = '0123456789abcdef'.repeat(2);
  const first = await ok('POST', `/api/games/${c2}/join`, { name: 'Dave', token });
  assert.equal(first.token, token);
  const again = await ok('POST', `/api/games/${c2}/join`, { name: 'Dave', token });
  assert.deepEqual(again, first);
  const renamed = await ok('POST', `/api/games/${c2}/join`, { name: 'Other', token });
  assert.deepEqual(renamed, first, 'same token returns the existing seat');
  assert.equal((await call('POST', `/api/games/${c2}/join`, { name: 'dave', token: 'f'.repeat(32) })).status, 409);
  assert.equal((await call('POST', `/api/games/${c2}/join`, { name: 'Eve', token: 'XYZ' })).status, 400);
  assert.equal((await call('POST', `/api/games/${c2}/join`, { name: 'Eve', token: 'A'.repeat(32) })).status, 400);
  assert.equal((await ok('GET', `/api/games/${c2}`)).players.length, 1);
}

// --- settings: board size and turn order
{
  const def = await ok('GET', `/api/games/${code}`);
  assert.equal(def.size, 14);
  assert.equal(def.turnOrder, 'standard');
  assert.equal((await call('POST', '/api/games', { size: 13 })).status, 400);
  const { code: c3 } = await ok('POST', '/api/games', { size: 16, turnOrder: 'snake' });
  let st = await ok('GET', `/api/games/${c3}`);
  assert.equal(st.size, 16);
  assert.equal(st.turnOrder, 'snake');
  const host = await ok('POST', `/api/games/${c3}/join`, { name: 'Host' });
  const guest = await ok('POST', `/api/games/${c3}/join`, { name: 'Guest' });
  await ok('POST', `/api/games/${c3}/ready`, { token: guest.token, commitment: 'c'.repeat(64), size: 16 });
  assert.equal((await call('POST', `/api/games/${c3}/settings`, { token: guest.token, size: 12 })).status, 403);
  assert.equal((await call('POST', `/api/games/${c3}/settings`, { token: host.token, size: 10 })).status, 400);
  await ok('POST', `/api/games/${c3}/settings`, { token: host.token, turnOrder: 'standard' });
  st = await ok('GET', `/api/games/${c3}`);
  assert.equal(st.turnOrder, 'standard');
  assert.equal(st.players.find((p) => p.name === 'Guest').ready, true, 'order change keeps placements');
  await ok('POST', `/api/games/${c3}/settings`, { token: host.token, size: 12 });
  st = await ok('GET', `/api/games/${c3}`);
  assert.equal(st.size, 12);
  assert.equal(st.players.find((p) => p.name === 'Guest').ready, false, 'size change un-readies');
  const stale = await call('POST', `/api/games/${c3}/ready`, { token: guest.token, commitment: 'c'.repeat(64), size: 16 });
  assert.equal(stale.status, 409, 'placement for the old size is refused');
}

const stream = await sse(code, players.Alice.token);
await sleep(200);
assert.equal(stream.events.at(-1).phase, 'lobby');
assert.equal(stream.events.at(-1).players.find((p) => p.name === 'Alice').online, true);
assert.ok(!JSON.stringify(stream.events.at(-1)).includes(players.Alice.token), 'token leaked');

assert.equal((await call('POST', `/api/games/${code}/start`, { token: players.Alice.token })).status, 409);
for (const name of Object.keys(players)) {
  await ok('POST', `/api/games/${code}/ready`, { token: players[name].token, commitment: 'a'.repeat(64) });
}
assert.equal((await call('POST', `/api/games/${code}/ready`, { token: players.Bob.token, commitment: 'XYZ' })).status, 400);
assert.equal((await call('POST', `/api/games/${code}/start`, { token: players.Bob.token })).status, 403);
assert.equal((await call('POST', `/api/games/${code}/start`, { token: 'f'.repeat(32) })).status, 401);
await ok('POST', `/api/games/${code}/start`, { token: players.Alice.token });

// --- play: shooters walk the grid in order; everyone reports truthfully
const byId = (s, id) => s.players.find((p) => p.id === id);
let next = 0;
let s = await ok('GET', `/api/games/${code}`);
assert.equal(s.phase, 'playing');
assert.equal(s.order.length, 3);
let maxTurns = 200;
const shotCounts = [];
while (s.phase === 'playing' && maxTurns--) {
  assert.equal(s.turnPhase, 'shooting');
  const shooter = byId(s, s.currentPlayerId);
  shotCounts.push(s.shotsAllowed);
  const cells = row(next, s.shotsAllowed);
  next += s.shotsAllowed;
  const other = Object.values(players).find((p) => p.playerId !== shooter.id);
  assert.equal((await call('POST', `/api/games/${code}/shots`, { token: other.token, cells })).status, 403);
  if (s.shotsAllowed > 1) {
    const r = await call('POST', `/api/games/${code}/shots`, { token: players[shooter.name].token, cells: cells.slice(1) });
    assert.equal(r.status, 400);
  }
  await ok('POST', `/api/games/${code}/shots`, { token: players[shooter.name].token, cells });
  s = await ok('GET', `/api/games/${code}`);
  assert.equal(s.turnPhase, 'reporting');
  for (const id of s.pendingReports) {
    const name = byId(s, id).name;
    await ok('POST', `/api/games/${code}/report`, {
      token: players[name].token,
      turn: s.turn,
      hits: hitsFor(fleets[name], cells),
    });
  }
  s = await ok('GET', `/api/games/${code}`);
}
assert.equal(s.phase, 'finished', 'game should finish');
assert.ok(shotCounts.includes(4) && shotCounts.some((n) => n < 4), 'shots per turn should drop as ships sink');
console.log(`finished after ${s.turns.length} turns; winners: ${s.winners.map((id) => byId(s, id).name)}`);
// Bob's fleet is the last reached by the sweep (rows 8-11), so Bob survives.
assert.deepEqual(s.winners.map((id) => byId(s, id).name), ['Bob']);
for (const name of ['Alice', 'Carol']) {
  const p = s.players.find((p) => p.name === name);
  assert.ok(p.eliminated && p.eliminatedTurn > 0);
  assert.deepEqual(Object.fromEntries(Object.entries(p.hits).map(([k, v]) => [k, v.length])), SIZES);
}

// --- reveal
for (const name of Object.keys(players)) {
  await ok('POST', `/api/games/${code}/reveal`, { token: players[name].token, salt: 'b'.repeat(64), ships: fleets[name] });
}
assert.equal(
  (await call('POST', `/api/games/${code}/reveal`, { token: players.Bob.token, salt: 'b'.repeat(64), ships: fleets.Bob })).status,
  409,
);
s = await ok('GET', `/api/games/${code}`);
assert.deepEqual(byId(s, players.Bob.playerId).reveal.ships, fleets.Bob);

await sleep(200);
assert.equal(stream.events.at(-1).phase, 'finished', 'SSE should have pushed the final state');
stream.close();

console.log(`E2E_OK ${code}`);
