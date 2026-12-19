// Pure game logic shared by the UI: geometry, fleet validation, commitments,
// hit computation and post-game verification. No DOM or network access here.
import { sha256Hex } from './sha256.ts';

/** Board sizes (cells per side) the host can choose. */
export const BOARD_SIZES = [
  { size: 12, name: 'Small', short: 'S' },
  { size: 14, name: 'Medium', short: 'M' },
  { size: 16, name: 'Large', short: 'L' },
] as const;
export const DEFAULT_SIZE = 14;
export const COLS = 'ABCDEFGHIJKLMNOP';
export const SHIP_TYPES = ['B', 'C', 'D', 'S'] as const;
export type ShipType = (typeof SHIP_TYPES)[number];
export const SHIP_LEN: Record<ShipType, number> = { B: 5, C: 4, D: 3, S: 2 };
export const SHIP_NAME: Record<ShipType, string> = {
  B: 'Battleship',
  C: 'Cruiser',
  D: 'Destroyer',
  S: 'Submarine',
};

/** Ship cells listed end to end. A missing or empty list means the ship isn't placed. */
export type Ships = Partial<Record<ShipType, number[]>>;
export type Hits = Record<ShipType, number>;

// Cells are numbered row by row: cell = row * size + col (both 0-based).
export const rowOf = (c: number, size: number) => Math.floor(c / size);
export const colOf = (c: number, size: number) => c % size;
export const cellAt = (row: number, col: number, size: number) => row * size + col;
export const label = (c: number, size: number) => COLS[colOf(c, size)] + (rowOf(c, size) + 1);
const onGrid = (r: number, c: number, size: number) => r >= 0 && r < size && c >= 0 && c < size;

export const emptyHits = (): Hits => ({ B: 0, C: 0, D: 0, S: 0 });

/**
 * A ship of `len` cells starting at `from` and pointing toward `toward`
 * (along a row, column or diagonal). Returns null if `toward` isn't in one of
 * the 8 directions or the ship would leave the grid.
 */
export function shipFrom(from: number, toward: number, len: number, size: number): number[] | null {
  const dr = rowOf(toward, size) - rowOf(from, size);
  const dc = colOf(toward, size) - colOf(from, size);
  if (dr === 0 && dc === 0) return null;
  if (dr !== 0 && dc !== 0 && Math.abs(dr) !== Math.abs(dc)) return null;
  const sr = Math.sign(dr);
  const sc = Math.sign(dc);
  const cells: number[] = [];
  for (let i = 0; i < len; i++) {
    const r = rowOf(from, size) + sr * i;
    const c = colOf(from, size) + sc * i;
    if (!onGrid(r, c, size)) return null;
    cells.push(cellAt(r, c, size));
  }
  return cells;
}

/** Cells from `a` to `b` inclusive, if they lie on one row, column or diagonal. */
export function lineBetween(a: number, b: number, size: number): number[] | null {
  const dr = rowOf(b, size) - rowOf(a, size);
  const dc = colOf(b, size) - colOf(a, size);
  if (dr !== 0 && dc !== 0 && Math.abs(dr) !== Math.abs(dc)) return null;
  const n = Math.max(Math.abs(dr), Math.abs(dc));
  const cells: number[] = [];
  for (let i = 0; i <= n; i++) {
    cells.push(cellAt(rowOf(a, size) + Math.sign(dr) * i, colOf(a, size) + Math.sign(dc) * i, size));
  }
  return cells;
}

/**
 * The end cell of the line from `a` that best follows the direction toward `b`,
 * snapped to the nearest of the 8 directions and kept on the grid.
 */
export function snapLine(a: number, b: number, size: number): number {
  const ar = rowOf(a, size);
  const ac = colOf(a, size);
  const dr = rowOf(b, size) - ar;
  const dc = colOf(b, size) - ac;
  const adr = Math.abs(dr);
  const adc = Math.abs(dc);
  const TAN_67_5 = 2.414;
  if (adc > TAN_67_5 * adr) return cellAt(ar, colOf(b, size), size);
  if (adr > TAN_67_5 * adc) return cellAt(rowOf(b, size), ac, size);
  const sr = Math.sign(dr);
  const sc = Math.sign(dc);
  let n = Math.round((adr + adc) / 2);
  while (n > 0 && !onGrid(ar + sr * n, ac + sc * n, size)) n--;
  return cellAt(ar + sr * n, ac + sc * n, size);
}

/** True if the cells form a contiguous straight line (row, column or diagonal). */
export function isStraight(cells: number[], size: number): boolean {
  if (cells.length < 2) return false;
  const dr = rowOf(cells[1], size) - rowOf(cells[0], size);
  const dc = colOf(cells[1], size) - colOf(cells[0], size);
  if (Math.abs(dr) > 1 || Math.abs(dc) > 1 || (dr === 0 && dc === 0)) return false;
  for (let i = 1; i < cells.length; i++) {
    if (rowOf(cells[i], size) - rowOf(cells[i - 1], size) !== dr) return false;
    if (colOf(cells[i], size) - colOf(cells[i - 1], size) !== dc) return false;
  }
  return true;
}

/** Returns an error message, or null if the fleet is complete and legal. */
export function validateFleet(ships: Ships, size: number): string | null {
  const used = new Set<number>();
  for (const t of SHIP_TYPES) {
    const cells = ships[t];
    if (!cells || cells.length === 0) return `${SHIP_NAME[t]} not placed`;
    if (cells.length !== SHIP_LEN[t]) return `${SHIP_NAME[t]} must be ${SHIP_LEN[t]} cells`;
    for (const c of cells) {
      if (!Number.isInteger(c) || c < 0 || c >= size * size) return `${SHIP_NAME[t]} is off the grid`;
      if (used.has(c)) return `${SHIP_NAME[t]} overlaps another ship at ${label(c, size)}`;
      used.add(c);
    }
    if (!isStraight(cells, size)) return `${SHIP_NAME[t]} is not a straight line`;
  }
  return null;
}

/** Ship type occupying a cell, if any. */
export function shipAt(ships: Ships, cell: number): ShipType | null {
  for (const t of SHIP_TYPES) if (ships[t]?.includes(cell)) return t;
  return null;
}

export function canonicalBoard(ships: Ships, salt: string, size: number): string {
  const parts = SHIP_TYPES.map((t) => {
    const sorted = [...(ships[t] ?? [])].sort((a, b) => a - b);
    return `${t}:${sorted.map((c) => label(c, size)).join(',')}`;
  });
  return `stn1|${parts.join('|')}|${salt}`;
}

export const commitmentOf = (ships: Ships, salt: string, size: number) =>
  sha256Hex(canonicalBoard(ships, salt, size));

/**
 * Moves ships placed on a board of size `from` to one of size `to`, keeping each
 * cell's row and column. Ships that no longer fit are left out (listed in `dropped`).
 */
export function resizeShips(ships: Ships, from: number, to: number): { ships: Ships; dropped: ShipType[] } {
  const out: Ships = {};
  const dropped: ShipType[] = [];
  for (const t of SHIP_TYPES) {
    const cells = ships[t];
    if (!cells?.length) continue;
    const moved = cells.map((c) => [rowOf(c, from), colOf(c, from)]);
    if (moved.every(([r, c]) => onGrid(r, c, to))) out[t] = moved.map(([r, c]) => cellAt(r, c, to));
    else dropped.push(t);
  }
  return { ships: out, dropped };
}

export function randomSalt(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

/** How many of `shots` hit each of my ship types. */
export function computeHits(ships: Ships, shots: number[]): Hits {
  const hits = emptyHits();
  for (const s of shots) {
    const t = shipAt(ships, s);
    if (t) hits[t]++;
  }
  return hits;
}

/** A random legal fleet. */
export function randomFleet(size: number): Ships {
  for (;;) {
    const ships: Ships = {};
    const used = new Set<number>();
    let ok = true;
    for (const t of SHIP_TYPES) {
      let placed = false;
      for (let attempt = 0; attempt < 200 && !placed; attempt++) {
        const from = Math.floor(Math.random() * size * size);
        const dir = [-1, 0, 1];
        const dr = dir[Math.floor(Math.random() * 3)];
        const dc = dir[Math.floor(Math.random() * 3)];
        if (dr === 0 && dc === 0) continue;
        const r = rowOf(from, size) + dr;
        const c = colOf(from, size) + dc;
        if (!onGrid(r, c, size)) continue;
        const cells = shipFrom(from, cellAt(r, c, size), SHIP_LEN[t], size);
        if (!cells || cells.some((x) => used.has(x))) continue;
        cells.forEach((x) => used.add(x));
        ships[t] = cells;
        placed = true;
      }
      if (!placed) { ok = false; break; }
    }
    if (ok) return ships;
  }
}

export interface TurnLike {
  n: number;
  cells: number[];
  reports: { player: number; hits: Hits }[];
  done: boolean;
}

export type Verification =
  | { status: 'pending' }
  | { status: 'ok' }
  | { status: 'bad'; problems: string[] };

/** After the game, check a player's revealed board against their commitment and reports. */
export function verifyReveal(
  playerId: number,
  commitment: string | null,
  reveal: { salt: string; ships: Ships } | null,
  turns: TurnLike[],
  size: number,
): Verification {
  if (!reveal) return { status: 'pending' };
  const problems: string[] = [];
  const fleetErr = validateFleet(reveal.ships, size);
  if (fleetErr) problems.push(`Illegal fleet: ${fleetErr}`);
  if (!commitment || commitmentOf(reveal.ships, reveal.salt, size) !== commitment) {
    problems.push('Revealed board does not match the committed hash');
  }
  for (const t of turns) {
    const rep = t.reports.find((r) => r.player === playerId);
    if (!rep) continue;
    const actual = computeHits(reveal.ships, t.cells);
    for (const k of SHIP_TYPES) {
      if (actual[k] !== rep.hits[k]) {
        problems.push(`Turn ${t.n}: reported ${k}×${rep.hits[k]} but board shows ${k}×${actual[k]}`);
      }
    }
  }
  return problems.length ? { status: 'bad', problems } : { status: 'ok' };
}
