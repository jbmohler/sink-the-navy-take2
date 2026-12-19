# Sink the Navy — Client/Server API

The backend (`server/`, Zig) and the frontend (`client/`, Svelte) talk **only** through
the HTTP API below. The server never sees a ship placement until the game is over.

All request and response bodies are JSON (`Content-Type: application/json`).
Errors return a non-2xx status with `{"error": "<message>"}`.

## Conventions

| Thing      | Format |
|------------|--------|
| Game code  | 6 characters from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` (no 0/O/1/I). Case-insensitive on input. |
| Board size | `size` cells per side: 12 (small), 14 (standard, the default) or 16 (large). |
| Cell       | Integer `0..size²-1`: `cell = (row - 1) * size + col`, where `col` 0 = `A`, 1 = `B`, …, `row` 1..size. Label = `"A1"` … e.g. `"N14"` on a 14×14 board. |
| Turn order | `"standard"`: 1, 2, …, n, 1, 2, … `"snake"`: 1, 2, …, n, n, …, 2, 1, 1, 2, … (the player at each end shoots twice in a row). Players who are out are skipped; in snake order the line ends at the last seat still in the game. |
| Player id  | Integer 1..255, unique within the game (assigned at join, never reused). |
| Token      | 32 hex chars, secret; made by the client (or the server) at `join`. Send it in the body (`"token"`) of every action and in the SSE query string. |
| Ship types | `B` battleship (5), `C` cruiser (4), `D` destroyer (3), `S` submarine (2). |
| Hits       | `{"B":n,"C":n,"D":n,"S":n}` — hit counts per ship type. |

## Endpoints

| Method & path | Body | Response | Notes |
|---|---|---|---|
| `POST /api/games` | `{"size"?,"turnOrder"?}` | `{"code"}` | Create a lobby. Defaults: size 14, standard order. |
| `POST /api/games/{code}/settings` | `{"token","size"?,"turnOrder"?}` | `{}` | Host only, lobby only. Changing the size un-readies every player (their commitments name cells of the old board); changing only the order keeps them. |
| `GET /api/games/{code}` | – | `GameState` | Public snapshot. |
| `GET /api/games/{code}/events?token=T` | – | `text/event-stream` | SSE: `event: state` with a `GameState` on connect and after every change; `: ping` comment every 15 s. Token optional; with it, the player is shown online. |
| `POST /api/games/{code}/join` | `{"name","token"?}` | `{"playerId","token"}` | Lobby only, max 12 players, names unique (case-insensitive), 1–20 chars. The first player to join is the host. `token` (optional, 32 lowercase hex) is chosen by the client so the join can be retried: if a player already has that token, that player is returned (in any phase) and nothing changes. Without it the server makes one. |
| `POST /api/games/{code}/ready` | `{"token","commitment","size"?}` | `{}` | Lobby only. `commitment` = 64 lowercase hex chars (see Commitment). `null` un-readies (to re-place ships). `size` (recommended) is the board size the ships were placed on; if the host has changed it meanwhile the call fails with 409. |
| `POST /api/games/{code}/start` | `{"token"}` | `{}` | Host only; ≥2 players, all ready. Shuffles the player order. |
| `POST /api/games/{code}/shots` | `{"token","cells":[…]}` | `{}` | Current shooter only, during `shooting`. Exactly `shotsAllowed` distinct cells that were never shot before. |
| `POST /api/games/{code}/report` | `{"token","turn","hits"}` | `{}` | During `reporting`, by each player in `pendingReports`. Reports how many of *this turn's* shots hit the reporter's own ships, per type. |
| `POST /api/games/{code}/kick` | `{"token","playerId"}` | `{}` | Lobby: host removes a player. Playing: host can always eliminate a player; anyone still in the game can eliminate a player who has been offline ≥ 60 s. |
| `POST /api/games/{code}/reveal` | `{"token","salt","ships"}` | `{}` | Once per player: when the game is finished, or earlier once the player is out (all ships sunk, or removed). An early reveal is held back from `GameState` until the game finishes. `ships` = `{"B":[cells…],"C":[…],"D":[…],"S":[…]}`; each list goes end to end along the ship. |

The server checks reports for plausibility: hits per type can't exceed that ship's unhit cells, and total hits can't exceed the turn's shot count. Only the clients can tell whether a report is *true*, and they check after the reveal.

## GameState

```jsonc
{
  "code": "ABC234",
  "phase": "lobby" | "playing" | "finished",
  "size": 14,                        // cells per side
  "turnOrder": "standard" | "snake",
  "hostId": 1,
  "players": [
    {
      "id": 1, "name": "Alice",
      "ready": true,                 // has a commitment
      "commitment": "ab12…" | null,
      "online": true,
      "offlineSecs": 0,              // seconds since last connection (0 if online)
      "eliminated": false,
      "eliminatedTurn": 0,           // turn in which the last ship sank (0 = not)
      "kicked": false,
      "hits": {"B":[3,7],"C":[],"D":[],"S":[5,5]},  // turn number of each hit, in order
      "revealed": false,             // has submitted a reveal (possibly still hidden)
      "reveal": null | {"salt":"…","ships":{"B":[…],"C":[…],"D":[…],"S":[…]}}
    }
  ],
  "order": [2, 1, 3],                // player ids in the fixed turn order (empty in lobby)
  "turn": 4,                         // current turn number (1-based; 0 in lobby)
  "turnPhase": "shooting" | "reporting" | null,
  "currentPlayerId": 3 | null,
  "shotsAllowed": 4,                 // for the current shooter
  "pendingReports": [1, 2],          // who still has to report this turn
  "turns": [                         // every turn so far, including the current one once shots are in
    {"n":1,"shooter":2,"cells":[0,15,30,45],
     "reports":[{"player":1,"hits":{"B":1,"C":0,"D":0,"S":0}}], "done":true,
     "back":false}                   // snake order: taken while the rotation ran backward
  ],
  "winners": [3]                     // set when phase = finished (more than one = tie)
}
```

The turn number goes up by one for every turn played, and every shot is labelled with its turn number.

## Commitment (anti-cheat)

Before the game, each client:

1. makes a 256-bit random salt (64 lowercase hex characters);
2. builds the canonical board string
   `stn1|B:<cells>|C:<cells>|D:<cells>|S:<cells>|<salt>`,
   where `<cells>` lists the ship's cell labels in ascending cell-index order, separated by
   commas, e.g. `stn1|B:A1,B2,C3,D4,E5|C:…|D:…|S:…|9f…`;
3. sends `commitment = hex(SHA-256(utf8(string)))`.

The board and salt stay in the browser (`localStorage`). After the game, every client reveals.
Each client then checks for itself that every other revealed board:

- hashes to its commitment;
- is a legal fleet (straight lines, correct lengths, inside the grid, no two of a player's ships on the same cell);
- matches every hit report that player made during the game.

## Game rules enforced by the server

- Shots per turn = the shooter's ships still afloat when the turn starts (1–4).
- A cell can be shot only once in the whole game.
- A turn ends when every player still in the game has reported. Players whose ships have all sunk, and kicked players, then leave the rotation.
- If one player is left, they win. If nobody is left, everyone who was still in at the start of that final turn is a winner (a tie).
