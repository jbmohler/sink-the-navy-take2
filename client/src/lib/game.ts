// Pure game logic shared by the UI: geometry, fleet validation, commitments,
// hit computation and post-game verification. No DOM or network access here.
import { sha256Hex } from './sha256.ts';

export const SIZE = 14;
export const COLS = 'ABCDEFGHIJKLMN';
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

export const rowOf = (c: number) => Math.floor(c / SIZE);
export const colOf = (c: number) => c % SIZE;
export const cellAt = (row: number, col: number) => row * SIZE + col;
export const label = (c: number) => COLS[colOf(c)] + (rowOf(c) + 1);

export const emptyHits = (): Hits => ({ B: 0, C: 0, D: 0, S: 0 });

/**
 * A ship of `len` cells starting at `from` and pointing toward `toward`
 * (along a row, column or diagonal). Returns null if `toward` isn't in one of
 * the 8 directions or the ship would leave the grid.
 */
export function shipFrom(from: number, toward: number, len: number): number[] | null {
  const dr = rowOf(toward) - rowOf(from);
  const dc = colOf(toward) - colOf(from);
  if (dr === 0 && dc === 0) return null;
  if (dr !== 0 && dc !== 0 && Math.abs(dr) !== Math.abs(dc)) return null;
  const sr = Math.sign(dr);
  const sc = Math.sign(dc);
  const cells: number[] = [];
  for (let i = 0; i < len; i++) {
    const r = rowOf(from) + sr * i;
    const c = colOf(from) + sc * i;
    if (r < 0 || r >= SIZE || c < 0 || c >= SIZE) return null;
    cells.push(cellAt(r, c));
  }
  return cells;
}

/** Cells from `a` to `b` inclusive, if they lie on one row, column or diagonal. */
export function lineBetween(a: number, b: number): number[] | null {
  const dr = rowOf(b) - rowOf(a);
  const dc = colOf(b) - colOf(a);
  if (dr !== 0 && dc !== 0 && Math.abs(dr) !== Math.abs(dc)) return null;
  const n = Math.max(Math.abs(dr), Math.abs(dc));
  const cells: number[] = [];
  for (let i = 0; i <= n; i++) cells.push(cellAt(rowOf(a) + Math.sign(dr) * i, colOf(a) + Math.sign(dc) * i));
  return cells;
}

/**
 * The end cell of the line from `a` that best follows the direction toward `b`,
 * snapped to the nearest of the 8 directions and kept on the grid.
 */
export function snapLine(a: number, b: number): number {
  const dr = rowOf(b) - rowOf(a);
  const dc = colOf(b) - colOf(a);
  const adr = Math.abs(dr);
  const adc = Math.abs(dc);
  const TAN_67_5 = 2.414;
  if (adc > TAN_67_5 * adr) return cellAt(rowOf(a), colOf(b));
  if (adr > TAN_67_5 * adc) return cellAt(rowOf(b), colOf(a));
  const sr = Math.sign(dr);
  const sc = Math.sign(dc);
  let n = Math.round((adr + adc) / 2);
  const fits = (k: number) => {
    const r = rowOf(a) + sr * k;
    const c = colOf(a) + sc * k;
    return r >= 0 && r < SIZE && c >= 0 && c < SIZE;
  };
  while (n > 0 && !fits(n)) n--;
  return cellAt(rowOf(a) + sr * n, colOf(a) + sc * n);
}

/** True if the cells form a contiguous straight line (row, column or diagonal). */
export function isStraight(cells: number[]): boolean {
  if (cells.length < 2) return false;
  const dr = rowOf(cells[1]) - rowOf(cells[0]);
  const dc = colOf(cells[1]) - colOf(cells[0]);
  if (Math.abs(dr) > 1 || Math.abs(dc) > 1 || (dr === 0 && dc === 0)) return false;
  for (let i = 1; i < cells.length; i++) {
    if (rowOf(cells[i]) - rowOf(cells[i - 1]) !== dr) return false;
    if (colOf(cells[i]) - colOf(cells[i - 1]) !== dc) return false;
  }
  return true;
}

/** Returns an error message, or null if the fleet is complete and legal. */
export function validateFleet(ships: Ships): string | null {
  const used = new Set<number>();
  for (const t of SHIP_TYPES) {
    const cells = ships[t];
    if (!cells || cells.length === 0) return `${SHIP_NAME[t]} not placed`;
    if (cells.length !== SHIP_LEN[t]) return `${SHIP_NAME[t]} must be ${SHIP_LEN[t]} cells`;
    for (const c of cells) {
      if (!Number.isInteger(c) || c < 0 || c >= SIZE * SIZE) return `${SHIP_NAME[t]} is off the grid`;
      if (used.has(c)) return `${SHIP_NAME[t]} overlaps another ship at ${label(c)}`;
      used.add(c);
    }
    if (!isStraight(cells)) return `${SHIP_NAME[t]} is not a straight line`;
  }
  return null;
}

/** Ship type occupying a cell, if any. */
export function shipAt(ships: Ships, cell: number): ShipType | null {
  for (const t of SHIP_TYPES) if (ships[t]?.includes(cell)) return t;
  return null;
}

export function canonicalBoard(ships: Ships, salt: string): string {
  const parts = SHIP_TYPES.map((t) => {
    const sorted = [...(ships[t] ?? [])].sort((a, b) => a - b);
    return `${t}:${sorted.map(label).join(',')}`;
  });
  return `stn1|${parts.join('|')}|${salt}`;
}

export const commitmentOf = (ships: Ships, salt: string) => sha256Hex(canonicalBoard(ships, salt));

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
export function randomFleet(): Ships {
  for (;;) {
    const ships: Ships = {};
    const used = new Set<number>();
    let ok = true;
    for (const t of SHIP_TYPES) {
      let placed = false;
      for (let attempt = 0; attempt < 200 && !placed; attempt++) {
        const from = Math.floor(Math.random() * SIZE * SIZE);
        const dir = [-1, 0, 1];
        const dr = dir[Math.floor(Math.random() * 3)];
        const dc = dir[Math.floor(Math.random() * 3)];
        if (dr === 0 && dc === 0) continue;
        const r = rowOf(from) + dr;
        const c = colOf(from) + dc;
        if (r < 0 || r >= SIZE || c < 0 || c >= SIZE) continue;
        const cells = shipFrom(from, cellAt(r, c), SHIP_LEN[t]);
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
): Verification {
  if (!reveal) return { status: 'pending' };
  const problems: string[] = [];
  const fleetErr = validateFleet(reveal.ships);
  if (fleetErr) problems.push(`Illegal fleet: ${fleetErr}`);
  if (!commitment || commitmentOf(reveal.ships, reveal.salt) !== commitment) {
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
