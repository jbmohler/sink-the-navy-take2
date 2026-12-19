// Browser smoke test: two players play through the UI until the game ends.
// Usage (in the Playwright Docker image): BASE=http://host:8080 OUT=/out node tests/ui.mjs
import { chromium } from 'playwright';
import assert from 'node:assert/strict';

const BASE = process.env.BASE ?? 'http://localhost:8080';
const OUT = process.env.OUT ?? '.';
const browser = await chromium.launch();
const mk = async (w, h) => {
  const ctx = await browser.newContext({ viewport: { width: w, height: h } });
  const page = await ctx.newPage();
  page.on('pageerror', (e) => console.log('PAGE ERROR', e.message));
  page.on('dialog', (d) => d.accept());
  return page;
};
const alice = await mk(1000, 1300);
const bob = await mk(390, 844); // phone-sized

await alice.goto(BASE);
await alice.getByRole('radio', { name: 'Snake draft' }).click();
await alice.getByRole('button', { name: 'Create game' }).click();
await alice.waitForURL(/\/g\/[A-Z0-9]{6}$/);
const url = alice.url();
const code = url.slice(-6);
await alice.getByLabel('Your name').fill('Alice');
await alice.getByRole('button', { name: 'Join game' }).click();

await bob.goto(BASE);
await bob.getByPlaceholder('ABC234').fill(code.toLowerCase());
await bob.getByRole('button', { name: 'Join', exact: true }).click();
await bob.getByLabel('Your name').fill('Bob');
await bob.getByRole('button', { name: 'Join game' }).click();

// Alice places ships by hand: drag for the battleship, tap-tap for the rest.
const cell = (page, c) => page.locator(`[data-cell="${c}"]`);
async function drag(page, from, to) {
  const a = await cell(page, from).boundingBox();
  const b = await cell(page, to).boundingBox();
  await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2);
  await page.mouse.down();
  await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps: 5 });
  await page.mouse.up();
}
await drag(alice, 0, 1); // B: A1 → right, 5 cells (A1..E1)
await cell(alice, 15).click(); // C: B2 then diagonal toward C3
await cell(alice, 30).click();
await cell(alice, 33).click(); // D: F3 then down
await cell(alice, 47).click();
await alice.screenshot({ path: `${OUT}/1-placing.png`, fullPage: true });
await cell(alice, 100).click(); // S: C8 then left
await cell(alice, 99).click();
const placed = await alice.locator('.board .ship').count();
assert.equal(placed, 14, `expected 14 ship cells, got ${placed}`);
await alice.getByRole('button', { name: 'Confirm placement' }).click();

await bob.getByRole('button', { name: 'Random' }).click();
await bob.getByRole('button', { name: 'Confirm placement' }).click();
await bob.screenshot({ path: `${OUT}/2-bob-lobby.png`, fullPage: true });
await bob.screenshot({ path: `${OUT}/2b-bob-lobby-viewport.png` });

// The host enlarges the board: everyone must confirm again, ships keep their cells' labels.
await alice.getByRole('radio', { name: /Large/ }).click();
await bob.getByText('The board is now 16×16').waitFor();
assert.equal(await alice.locator('.board .cell').count(), 256);
assert.equal(await alice.locator('.board .ship').count(), 14, 'ships survive the resize');
assert.equal(await alice.locator('[data-cell="16"] .ship').count(), 0, 'B2 moved from cell 15 to 17');
assert.equal(await alice.locator('[data-cell="17"] .ship').count(), 1);
await alice.getByRole('button', { name: 'Confirm placement' }).click();
await bob.getByRole('button', { name: 'Confirm placement' }).click();
await bob.screenshot({ path: `${OUT}/2c-bob-large-lobby.png` });

await alice.getByRole('button', { name: 'Start game' }).click();
await alice.waitForSelector('text=/Turn 1/');

// Each turn the shooter taps the next unshot cells and fires.
let nextCell = 0;
const shooters = []; // who fired, turn by turn
for (let turn = 0; turn < 120; turn++) {
  const status = await alice.locator('.statusbar .status').innerText();
  if (status.startsWith('Game over')) break;
  let shooter = null;
  for (const p of [alice, bob]) {
    if ((await p.locator('.statusbar .status').innerText()).includes('your turn')) shooter = p;
  }
  if (!shooter) {
    await alice.waitForTimeout(100);
    continue;
  }
  const btn = shooter.getByRole('button', { name: /^Fire \d+ shots?$/ });
  const n = Number((await btn.innerText()).match(/\d+/)[0]);
  for (let i = 0; i < n; i++) {
    while ((await cell(shooter, nextCell).locator('.shot').count()) > 0) nextCell++;
    await cell(shooter, nextCell).click();
    nextCell++;
  }
  if (turn === 2) await shooter.screenshot({ path: `${OUT}/3-aiming.png`, fullPage: true });
  const before = await shooter.locator('.statusbar .status').innerText();
  shooters.push(shooter === alice ? 'A' : 'B');
  await btn.click();
  // Wait for the next turn to begin (in snake order the same player may shoot again).
  await shooter.waitForFunction((old) => {
    const t = document.querySelector('.statusbar .status')?.textContent ?? '';
    return t !== old && !t.includes('waiting for hit reports');
  }, before);
  if (turn === 5) {
    await alice.locator('.board .shot').first().click(); // highlight turn 1
    await alice.screenshot({ path: `${OUT}/4-midgame.png`, fullPage: true });
    await bob.screenshot({ path: `${OUT}/5-midgame-phone.png`, fullPage: true });
    await bob.screenshot({ path: `${OUT}/5b-midgame-phone-viewport.png` });
    await alice.locator('.board .shot').first().click();

    // Notes on Bob: a dragged line (snapped to a diagonal), a ✕ mark, then erase the line.
    await alice.getByRole('button', { name: /^Bob/ }).click();
    await drag(alice, 6 * 14 + 2, 9 * 14 + 6); // C7 toward G10 → snaps to the diagonal C7–G11
    assert.equal(await alice.locator('.notes .ln').count(), 1, 'line drawn');
    await alice.getByRole('radio', { name: '✕ Mark' }).click();
    await cell(alice, 13 * 14 + 13).click();
    assert.equal(await alice.locator('.notes path.mk').count(), 1, 'mark drawn');
    await alice.screenshot({ path: `${OUT}/4b-notes.png`, fullPage: true });
    await bob.screenshot({ path: `${OUT}/4c-bob-no-notes.png`, fullPage: true });
    assert.equal(await bob.locator('.notes').count(), 0, 'notes are private');
    await alice.getByRole('radio', { name: 'Eraser' }).click();
    await cell(alice, 8 * 14 + 4).click(); // E9, on the line
    assert.equal(await alice.locator('.notes .ln').count(), 0, 'line erased');
    await alice.getByRole('button', { name: 'Done' }).click();
    assert.equal(await alice.locator('.notes').count(), 0, 'notes hidden when not selected');
    await alice.getByRole('button', { name: 'Show game info' }).click();
    await alice.getByLabel('show notes on everyone').check();
    assert.equal(await alice.locator('.notes path.mk').count(), 1, 'show all');
    await alice.screenshot({ path: `${OUT}/4d-footer-open.png` });
    await alice.reload();
    await alice.getByRole('button', { name: 'Show game info' }).click();
    await alice.getByLabel('show notes on everyone').check();
    assert.equal(await alice.locator('.notes path.mk').count(), 1, 'notes survive reload');
    await alice.getByRole('button', { name: 'Hide game info' }).click();
  }
}
await alice.waitForSelector('text=/Game over/');
// Snake draft with two players: 1, 2, 2, 1, 1, 2 …
const first = shooters[0];
const other = first === 'A' ? 'B' : 'A';
assert.deepEqual(shooters.slice(0, 6), [first, other, other, first, first, other], `snake order: ${shooters.join('')}`);
await alice.waitForSelector('text=/verified/', { timeout: 5000 });
const verified = await alice.locator('.verify.ok').count();
assert.equal(verified, 2, 'both boards should verify');
await alice.locator('button:has-text("show board")').first().click();
await alice.screenshot({ path: `${OUT}/6-finished.png`, fullPage: true });
console.log('status:', await alice.locator('.statusbar .status').innerText());
console.log('UI_OK');
await browser.close();
