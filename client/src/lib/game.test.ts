// Run: npm test (node --experimental-strip-types)
import assert from 'node:assert/strict';
import { sha256Hex } from './sha256.ts';
import {
  canonicalBoard,
  commitmentOf,
  computeHits,
  label,
  lineBetween,
  randomFleet,
  resizeShips,
  shipFrom,
  snapLine,
  validateFleet,
  verifyReveal,
  type Ships,
} from './game.ts';

assert.equal(sha256Hex(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
assert.equal(sha256Hex('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
assert.equal(
  sha256Hex('a'.repeat(1000)),
  '41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3',
);

assert.equal(label(0, 14), 'A1');
assert.equal(label(195, 14), 'N14');
assert.equal(label(143, 12), 'L12');
assert.equal(label(255, 16), 'P16');
assert.deepEqual(shipFrom(0, 15, 3, 14), [0, 15, 30]); // diagonal A1-B2-C3
assert.deepEqual(shipFrom(13, 12, 2, 14), [13, 12]); // leftward
assert.equal(shipFrom(0, 2 * 14 + 1, 3, 14), null); // knight move isn't a line
assert.equal(shipFrom(12, 13, 3, 14), null); // runs off the grid

assert.deepEqual(lineBetween(0, 30, 14), [0, 15, 30]); // diagonal A1-C3
assert.deepEqual(lineBetween(3, 0, 14), [3, 2, 1, 0]);
assert.deepEqual(lineBetween(5, 5, 14), [5]);
assert.equal(lineBetween(0, 29, 14), null);
assert.equal(snapLine(0, 3 * 14 + 1, 14), 3 * 14); // steep: snaps to the column
assert.equal(snapLine(0, 14 + 5, 14), 5); // shallow: snaps to the row
assert.equal(snapLine(0, 3 * 14 + 2, 14), 3 * 14 + 3); // near-diagonal
assert.equal(snapLine(12, 2 * 14 + 13, 14), 14 + 13); // diagonal kept on the grid

const fleet: Ships = { B: [0, 1, 2, 3, 4], C: [14, 15, 16, 17], D: [28, 29, 30], S: [42, 43] };
assert.equal(validateFleet(fleet, 14), null);
assert.match(validateFleet({ ...fleet, S: [42, 44] }, 14)!, /straight/);
assert.match(validateFleet({ ...fleet, S: [4, 5] }, 14)!, /overlaps/);
// Diagonals may cross without sharing a cell.
assert.equal(validateFleet({ B: [0, 15, 30, 45, 60], C: [3, 16, 29, 42], D: [130, 131, 132], S: [180, 181] }, 14), null);

for (const n of [12, 14, 16]) {
  for (let i = 0; i < 50; i++) assert.equal(validateFleet(randomFleet(n), n), null);
}
// A ship wrapping round the edge of a smaller board is not straight.
assert.match(validateFleet({ ...fleet, S: [11, 12] }, 12)!, /straight/);

assert.equal(
  canonicalBoard(fleet, 'ff', 14),
  'stn1|B:A1,B1,C1,D1,E1|C:A2,B2,C2,D2|D:A3,B3,C3|S:A4,B4|ff',
);
assert.deepEqual(computeHits(fleet, [0, 1, 43, 100]), { B: 2, C: 0, D: 0, S: 1 });

const salt = 'ab'.repeat(32);
const commitment = commitmentOf(fleet, salt, 14);
const turns = [{ n: 1, cells: [0, 43, 100], reports: [{ player: 7, hits: { B: 1, C: 0, D: 0, S: 1 } }], done: true }];
assert.deepEqual(verifyReveal(7, commitment, { salt, ships: fleet }, turns, 14), { status: 'ok' });
const lie = [{ ...turns[0], reports: [{ player: 7, hits: { B: 0, C: 0, D: 0, S: 1 } }] }];
assert.equal(verifyReveal(7, commitment, { salt, ships: fleet }, lie, 14).status, 'bad');
assert.equal(verifyReveal(7, commitment, { salt: 'cd'.repeat(32), ships: fleet }, turns, 14).status, 'bad');

// Resizing keeps each cell's row and column; ships that no longer fit are dropped.
{
  // 14×14: B on row 1 (A1–E1), C on N1–N4 (column N), D on A12–C12, S on L14–M14.
  const ships: Ships = { B: [0, 1, 2, 3, 4], C: [13, 27, 41, 55], D: [154, 155, 156], S: [193, 194] };
  const small = resizeShips(ships, 14, 12);
  assert.deepEqual(small.dropped, ['C', 'S']);
  assert.deepEqual(small.ships, { B: [0, 1, 2, 3, 4], D: [132, 133, 134] });
  const large = resizeShips(ships, 14, 16);
  assert.deepEqual(large.dropped, []);
  assert.deepEqual(large.ships.C!.map((c) => label(c, 16)), ['N1', 'N2', 'N3', 'N4']);
  assert.deepEqual(large.ships.S!.map((c) => label(c, 16)), ['L14', 'M14']);
  // Same labels, so the commitment string is the same on either board.
  assert.equal(canonicalBoard(large.ships, 'ff', 16), canonicalBoard(ships, 'ff', 14));
}

console.log('client logic tests passed');
