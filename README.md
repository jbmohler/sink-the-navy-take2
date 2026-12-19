# Sink the Navy

An electronic version of the paper game *Sink the Navy*: a battleship game for 2–12 players
on one shared grid, played from the browser. The host picks the board size (12×12, 14×14 or 16×16)
and the turn order (standard, or snake draft where the order reverses at each end).

```
docker build -t sink-the-navy .
docker run -d -p 8080:8080 -v stn-data:/data --name sink-the-navy sink-the-navy
# → http://localhost:8080
```

or `docker compose up -d --build`.

## Layout

| Path | What |
|---|---|
| `API.md` | The contract between server and client: endpoints, GameState, commitment scheme. |
| `server/` | Backend in Zig 0.15 (std only, no dependencies). |
| `server/src/game.zig` | Game rules (pure logic plus unit tests). |
| `server/src/store.zig` | In-memory registry, one JSON file per game in `$DATA_DIR/games/`, SSE fan-out. |
| `server/src/api.zig` | `/api/*` routes, including the SSE stream. |
| `server/src/http.zig` | Minimal HTTP/1.1 and static file serving. |
| `client/` | Svelte 5 + TypeScript, built by Vite into static files that the server serves. |
| `client/src/lib/game.ts` | Client-side rules: geometry, fleet validation, commitments, verification. |
| `tests/` | End-to-end API test and Playwright browser test. |

The server is configured by environment variables: `PORT` (8080), `DATA_DIR` (`/data`),
`PUBLIC_DIR` (`/app/public`). Games idle for 7 days are deleted.

## How the cheat-proofing works

Ship placements never leave the browser during a game. When you confirm your placement,
the client sends only `SHA-256("stn1|B:…|C:…|D:…|S:…|<256-bit random salt>")`. Each turn,
your own client computes how many of the shots hit your ships and reports the count per ship
type, automatically. When the game ends, every client reveals its board and salt. Every
other client then checks that the board matches the hash, is a legal fleet, and agrees with
every hit report that player made. A ✓ or ⚠ appears on each navy card.

Tap an opponent's name on their navy card to draw private notes about them on the grid: lines
(snapped to rows, columns and diagonals), ✕ and ? marks. Notes stay in this browser and are
included in the backup file; they are never sent to the server.

Your board is kept in `localStorage`. Use **Download backup** if you might switch browsers
mid-game; the backup also holds your player token, so it restores your seat too.

## Development (everything runs in Docker)

```
# Server unit tests (Zig toolchain image = Dockerfile stage "zig")
docker build --target zig -t stn-zig .
server/ztest.sh build test --summary all

# Client: tests, type-check, build
docker run --rm -v "$PWD/client":/src:ro node:22-alpine sh -c \
  'cp -r /src /w && cd /w && npm ci && npm test && npm run check && npm run build'

# End-to-end tests against a running container
docker network create stn-test
docker run -d --name stn-srv --network stn-test sink-the-navy
docker run --rm --network stn-test -v "$PWD/tests":/t:ro -e BASE=http://stn-srv:8080 \
  node:22-alpine node /t/e2e.mjs
docker run --rm --network stn-test -v "$PWD/tests":/t:ro -e BASE=http://stn-srv:8080 -e OUT=/tmp \
  mcr.microsoft.com/playwright:v1.49.0-noble sh -c \
  'mkdir /w && cd /w && npm i playwright@1.49.0 && cp /t/ui.mjs . && node ui.mjs'
```
