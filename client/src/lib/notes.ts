// Private annotations about opponents, drawn on the grid. Kept only in this browser
// (and in the backup file); never sent to the server.
import { lineBetween } from './game.ts';

export type MarkKind = 'x' | '?';

export interface Notes {
  /** Straight lines, as [from cell, to cell]. */
  lines: [number, number][];
  /** Cell marks; keys are cell numbers (strings, as in JSON). */
  marks: Record<string, MarkKind>;
}

/** Notes by opponent player id. */
export type AllNotes = Record<string, Notes>;

/** One color per seat in the turn order. */
export const NOTE_COLORS = [
  '#d81b60', '#2e7d32', '#ef6c00', '#8e24aa', '#00897b', '#6d4c41',
  '#9e9d24', '#546e7a', '#f06292', '#558b2f', '#bf360c', '#4a148c',
];
// (No blues: the grid already uses blue for zones, my ships and the last turn.)

export const emptyNotes = (): Notes => ({ lines: [], marks: {} });

const key = (code: string) => `stn:notes:${code.toUpperCase()}`;

export function loadNotes(code: string): AllNotes {
  try {
    const raw = localStorage.getItem(key(code));
    return raw ? (JSON.parse(raw) as AllNotes) : {};
  } catch {
    return {};
  }
}

export function saveNotes(code: string, notes: AllNotes): void {
  localStorage.setItem(key(code), JSON.stringify(notes));
}

export function clearNotes(code: string): void {
  localStorage.removeItem(key(code));
}

export function hasNotes(n: Notes | undefined): boolean {
  return !!n && (n.lines.length > 0 || Object.keys(n.marks).length > 0);
}

export function addLine(n: Notes, a: number, b: number): Notes {
  const same = n.lines.some(([x, y]) => (x === a && y === b) || (x === b && y === a));
  return same ? n : { ...n, lines: [...n.lines, [a, b]] };
}

/** Sets a mark on the cell, or removes it if the cell already has that mark. */
export function toggleMark(n: Notes, cell: number, kind: MarkKind): Notes {
  const marks = { ...n.marks };
  if (marks[cell] === kind) delete marks[cell];
  else marks[cell] = kind;
  return { ...n, marks };
}

/** Removes the mark on the cell and every line through it. */
export function eraseAt(n: Notes, cell: number, size: number): Notes {
  const marks = { ...n.marks };
  delete marks[cell];
  return { lines: n.lines.filter(([a, b]) => !lineBetween(a, b, size)?.includes(cell)), marks };
}
