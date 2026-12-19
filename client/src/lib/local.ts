// Per-game secrets kept only in this browser: player token, ship placement and salt.
import type { Ships } from './game.ts';
import { loadNotes, saveNotes } from './notes.ts';

export interface LocalGame {
  code: string;
  playerId: number;
  token: string;
  ships: Ships;
  /** Board size the ships were placed on (missing in older saves: 14). */
  size?: number;
  /** Set once the placement is committed; never changes after that. */
  salt: string | null;
}

const key = (code: string) => `stn:${code.toUpperCase()}`;

export function loadLocal(code: string): LocalGame | null {
  try {
    const raw = localStorage.getItem(key(code));
    return raw ? (JSON.parse(raw) as LocalGame) : null;
  } catch {
    return null;
  }
}

export function saveLocal(g: LocalGame): void {
  localStorage.setItem(key(g.code), JSON.stringify(g));
}

/**
 * A join that was sent but whose reply may not have arrived. The token is
 * saved before the request goes out, so a retry gets the same seat back.
 */
export interface PendingJoin {
  name: string;
  token: string;
}

const pendingKey = (code: string) => `stn:pending:${code.toUpperCase()}`;

export function newToken(): string {
  const b = crypto.getRandomValues(new Uint8Array(16));
  return Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
}

export function loadPending(code: string): PendingJoin | null {
  try {
    const raw = localStorage.getItem(pendingKey(code));
    return raw ? (JSON.parse(raw) as PendingJoin) : null;
  } catch {
    return null;
  }
}

export function savePending(code: string, p: PendingJoin): void {
  localStorage.setItem(pendingKey(code), JSON.stringify(p));
}

export function clearPending(code: string): void {
  localStorage.removeItem(pendingKey(code));
}

export function clearLocal(code: string): void {
  localStorage.removeItem(key(code));
}

/** Downloads a backup of the secrets (including the token) and my notes as a JSON file. */
export function exportLocal(g: LocalGame): void {
  const data = { format: 'sink-the-navy-backup-1', ...g, notes: loadNotes(g.code) };
  const blob = new Blob([JSON.stringify(data, null, 2)], {
    type: 'application/json',
  });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = `sink-the-navy-${g.code}-player${g.playerId}.json`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

export async function importLocal(file: File, code: string): Promise<LocalGame> {
  const data = JSON.parse(await file.text());
  if (data.format !== 'sink-the-navy-backup-1') throw new Error('Not a Sink the Navy backup file');
  if (String(data.code).toUpperCase() !== code.toUpperCase()) throw new Error(`Backup is for game ${data.code}`);
  const g: LocalGame = {
    code: data.code,
    playerId: data.playerId,
    token: data.token,
    ships: data.ships ?? {},
    size: data.size,
    salt: data.salt ?? null,
  };
  saveLocal(g);
  if (data.notes && typeof data.notes === 'object') saveNotes(code, data.notes);
  return g;
}
