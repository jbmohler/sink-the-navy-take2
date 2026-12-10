// Typed wrapper around the server API (see /API.md).
import type { Hits, ShipType, Ships } from './game.ts';

export type Phase = 'lobby' | 'playing' | 'finished';

export interface PlayerState {
  id: number;
  name: string;
  ready: boolean;
  commitment: string | null;
  online: boolean;
  offlineSecs: number;
  eliminated: boolean;
  eliminatedTurn: number;
  kicked: boolean;
  hits: Record<ShipType, number[]>;
  /** Board submitted (the board itself is only published once the game is over). */
  revealed: boolean;
  reveal: { salt: string; ships: Ships } | null;
}

export interface TurnState {
  n: number;
  shooter: number;
  cells: number[];
  reports: { player: number; hits: Hits }[];
  done: boolean;
}

export interface GameState {
  code: string;
  phase: Phase;
  hostId: number;
  players: PlayerState[];
  order: number[];
  turn: number;
  turnPhase: 'shooting' | 'reporting' | null;
  currentPlayerId: number | null;
  shotsAllowed: number;
  pendingReports: number[];
  turns: TurnState[];
  winners: number[];
}

export class ApiError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

async function call<T>(method: string, path: string, body?: unknown): Promise<T> {
  const res = await fetch(path, {
    method,
    headers: body === undefined ? {} : { 'Content-Type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let data: any = {};
  try {
    data = text ? JSON.parse(text) : {};
  } catch {
    /* non-JSON error page */
  }
  if (!res.ok) throw new ApiError(res.status, data.error ?? `HTTP ${res.status}`);
  return data as T;
}

const g = (code: string, action = '') => `/api/games/${encodeURIComponent(code)}${action ? '/' + action : ''}`;

export const api = {
  create: () => call<{ code: string }>('POST', '/api/games', {}),
  state: (code: string) => call<GameState>('GET', g(code)),
  /** `token` is chosen by the client so that a retried join returns the same seat. */
  join: (code: string, name: string, token: string) =>
    call<{ playerId: number; token: string }>('POST', g(code, 'join'), { name, token }),
  ready: (code: string, token: string, commitment: string | null) =>
    call<{}>('POST', g(code, 'ready'), { token, commitment }),
  start: (code: string, token: string) => call<{}>('POST', g(code, 'start'), { token }),
  shots: (code: string, token: string, cells: number[]) => call<{}>('POST', g(code, 'shots'), { token, cells }),
  report: (code: string, token: string, turn: number, hits: Hits) =>
    call<{}>('POST', g(code, 'report'), { token, turn, hits }),
  kick: (code: string, token: string, playerId: number) => call<{}>('POST', g(code, 'kick'), { token, playerId }),
  reveal: (code: string, token: string, salt: string, ships: Ships) =>
    call<{}>('POST', g(code, 'reveal'), { token, salt, ships }),
};

/** Opens the SSE stream; returns a function that closes it. EventSource reconnects by itself. */
export function subscribe(
  code: string,
  token: string | undefined,
  onState: (s: GameState) => void,
  onStatus: (connected: boolean) => void,
): () => void {
  const url = g(code, 'events') + (token ? `?token=${encodeURIComponent(token)}` : '');
  const es = new EventSource(url);
  es.addEventListener('state', (ev) => {
    onStatus(true);
    onState(JSON.parse((ev as MessageEvent).data));
  });
  es.onerror = () => onStatus(false);
  return () => es.close();
}
