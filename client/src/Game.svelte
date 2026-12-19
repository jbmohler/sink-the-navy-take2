<script lang="ts">
  import Grid, { type CellView, type NoteLayer } from './Grid.svelte';
  import NavyCard from './NavyCard.svelte';
  import Help from './Help.svelte';
  import SettingsPicker from './SettingsPicker.svelte';
  import { api, subscribe, ApiError, type GameState, type PlayerState, type Settings } from './lib/api.ts';
  import {
    SHIP_LEN,
    SHIP_NAME,
    SHIP_TYPES,
    DEFAULT_SIZE,
    commitmentOf,
    computeHits,
    label,
    randomFleet,
    randomSalt,
    resizeShips,
    shipAt,
    shipFrom,
    snapLine,
    validateFleet,
    verifyReveal,
    type ShipType,
    type Ships,
  } from './lib/game.ts';
  import {
    clearLocal,
    clearPending,
    exportLocal,
    importLocal,
    loadLocal,
    loadPending,
    newToken,
    saveLocal,
    savePending,
    type LocalGame,
  } from './lib/local.ts';
  import {
    NOTE_COLORS,
    addLine,
    emptyNotes,
    eraseAt,
    hasNotes,
    loadNotes,
    saveNotes,
    toggleMark,
    type AllNotes,
    type Notes,
  } from './lib/notes.ts';

  let { code }: { code: string } = $props();

  let gs = $state<GameState | null>(null);
  /** Token of the SSE stream that delivered `gs` (undefined: spectator stream or plain fetch). */
  let gsToken = $state<string | undefined>(undefined);
  let receivedAt = $state(Date.now());
  let now = $state(Date.now());
  let notFound = $state(false);
  let connected = $state(false);
  // App remounts this component (via {#key}) when the code changes.
  // svelte-ignore state_referenced_locally
  let local = $state<LocalGame | null>(loadLocal(code));
  let error = $state('');
  /** An informational message (e.g. the host changed the board size). */
  let notice = $state('');
  let busy = $state(false);
  let joinName = $state(localStorage.getItem('stn:name') ?? '');

  // Placement
  let selected = $state<ShipType>('B');
  let anchor = $state<number | null>(null);
  let dragStart = $state<number | null>(null);
  let hover = $state<number | null>(null);

  // Play
  let downCell: number | null = null;
  let pending = $state<number[]>([]);
  let highlightTurn = $state<number | null>(null);
  let boardOf = $state<number | null>(null);
  let showMine = $state(true);
  let reportedTurn = $state(0);
  let revealState = $state<'idle' | 'sent' | 'failed'>('idle');

  // Notes about opponents (private to this browser)
  // svelte-ignore state_referenced_locally
  let notes = $state<AllNotes>(loadNotes(code));
  let notesFor = $state<number | null>(null);
  const NOTE_TOOLS = [['line', '╱ Line'], ['x', '✕ Mark'], ['?', '? Mark'], ['erase', 'Eraser']] as const;
  let noteTool = $state<(typeof NOTE_TOOLS)[number][0]>('line');
  let noteStart = $state<number | null>(null);
  let showAllNotes = $state(false);

  const token = $derived(local?.token);
  const myShips = $derived<Ships>(local?.ships ?? {});
  const size = $derived(gs?.size ?? DEFAULT_SIZE);
  const cellLabel = (c: number) => label(c, size);

  // ------------------------------------------------------------ connection

  $effect(() => {
    let cancelled = false;
    api.state(code).then(
      (s) => { if (!cancelled && !gs) { gs = s; receivedAt = Date.now(); } },
      (e) => { if (e instanceof ApiError && e.status === 404) notFound = true; },
    );
    return () => { cancelled = true; };
  });

  $effect(() => {
    if (notFound) return;
    const t = token;
    return subscribe(
      code,
      t,
      (s) => { gs = s; gsToken = t; receivedAt = Date.now(); },
      (c) => (connected = c),
    );
  });

  $effect(() => {
    const t = setInterval(() => (now = Date.now()), 5000);
    return () => clearInterval(t);
  });

  // ------------------------------------------------------------ derived

  const me = $derived<PlayerState | null>(
    gs && local ? (gs.players.find((p) => p.id === local!.playerId) ?? null) : null,
  );
  const byId = $derived(new Map((gs?.players ?? []).map((p) => [p.id, p])));
  const nameOf = (id: number | null) => (id === null ? '?' : (byId.get(id)?.name ?? '?'));
  const isHost = $derived(!!me && gs?.hostId === me.id);
  const placing = $derived(gs?.phase === 'lobby' && !!me && !me.ready);
  const myTurn = $derived(
    gs?.phase === 'playing' && gs.turnPhase === 'shooting' && !!me && gs.currentPlayerId === me.id,
  );

  /** My committed board no longer matches what's stored here (lost or replaced). */
  const boardMismatch = $derived(
    !!me?.commitment && (!local?.salt || commitmentOf(local.ships, local.salt, local.size ?? DEFAULT_SIZE) !== me.commitment),
  );

  const shotTurn = $derived.by(() => {
    const m = new Map<number, number>();
    for (const t of gs?.turns ?? []) for (const c of t.cells) m.set(c, t.n);
    return m;
  });
  const lastDone = $derived([...(gs?.turns ?? [])].reverse().find((t) => t.done) ?? null);
  const recentTurn = $derived(lastDone?.n ?? 0);

  /** Seat number in the fixed turn order (1-based). */
  const seat = $derived(new Map((gs?.order ?? []).map((id, i) => [id, i + 1])));

  /** Turn order, but with players who are out (sunk or removed) moved to the bottom. */
  const cardOrder = $derived.by(() => {
    if (!gs) return [];
    if (!gs.order.length) return gs.players;
    const all = gs.order.map((id) => byId.get(id)!).filter(Boolean);
    const out = (p: PlayerState) => (p.eliminated || p.kicked) && !gs!.winners.includes(p.id);
    return [...all.filter((p) => !out(p)), ...all.filter(out)];
  });

  const verifications = $derived.by(() => {
    const m = new Map<number, ReturnType<typeof verifyReveal>>();
    if (gs?.phase !== 'finished') return m;
    for (const p of gs.players) m.set(p.id, verifyReveal(p.id, p.commitment, p.reveal, gs.turns, gs.size));
    return m;
  });

  const preview = $derived.by(() => {
    if (!placing) return null;
    const from = dragStart ?? anchor;
    if (from === null || hover === null || hover === from) return null;
    const cells = shipFrom(from, hover, SHIP_LEN[selected], size);
    if (!cells) return null;
    const others = SHIP_TYPES.filter((t) => t !== selected).flatMap((t) => myShips[t] ?? []);
    return { cells, ok: !cells.some((c) => others.includes(c)) };
  });

  const canNote = (p: PlayerState) => gs?.phase !== 'lobby' && p.id !== me?.id;
  const noteColor = (id: number) => NOTE_COLORS[((seat.get(id) ?? id) - 1) % NOTE_COLORS.length];

  const noteLayers = $derived<NoteLayer[]>(
    (gs?.players ?? [])
      .filter((p) => canNote(p) && (p.id === notesFor || showAllNotes) && hasNotes(notes[p.id]))
      .map((p) => ({
        id: p.id,
        color: noteColor(p.id),
        ...notes[p.id],
        faint: notesFor !== null && p.id !== notesFor,
      })),
  );

  const notePreview = $derived.by(() => {
    if (notesFor === null || noteTool !== 'line' || noteStart === null || hover === null) return null;
    const b = snapLine(noteStart, hover, size);
    return b === noteStart ? null : { a: noteStart, b, color: noteColor(notesFor) };
  });

  const overlayShips = $derived(boardOf !== null ? (byId.get(boardOf)?.reveal?.ships ?? null) : null);

  const cells = $derived.by<CellView[]>(() => {
    const out: CellView[] = [];
    for (let c = 0; c < size * size; c++) {
      const ship = showMine || placing ? shipAt(myShips, c) : null;
      const shot = shotTurn.get(c);
      out.push({
        ship,
        shot,
        hitMine: !!ship && shot !== undefined,
        pending: pending.includes(c) ? gs?.turn : undefined,
        highlight: highlightTurn !== null && shot === highlightTurn,
        recent: shot !== undefined && shot === recentTurn,
        preview: preview?.cells.includes(c) ? (preview.ok ? 'ok' : 'bad') : undefined,
        anchor: placing && anchor === c,
        overlay: overlayShips ? shipAt(overlayShips, c) : null,
      });
    }
    return out;
  });

  const status = $derived.by(() => {
    if (!gs) return '';
    if (gs.phase === 'lobby') {
      const waiting = gs.players.filter((p) => !p.ready).map((p) => p.name);
      if (gs.players.length < 2) return 'Placing ships — waiting for more players to join';
      if (waiting.length) return `Placing ships — waiting for ${waiting.join(', ')}`;
      return `All ships placed — waiting for ${nameOf(gs.hostId)} to start the game`;
    }
    if (gs.phase === 'playing') {
      if (gs.turnPhase === 'reporting') {
        return `Turn ${gs.turn} — waiting for hit reports from ${gs.pendingReports.map(nameOf).join(', ')}`;
      }
      const n = gs.shotsAllowed;
      if (myTurn) return `Turn ${gs.turn} — your turn: place ${n} shot${n === 1 ? '' : 's'}`;
      return `Turn ${gs.turn} — awaiting ${nameOf(gs.currentPlayerId)} (${n} shot${n === 1 ? '' : 's'})`;
    }
    const w = gs.winners.map(nameOf);
    return w.length > 1 ? `Game over — tie between ${w.join(', ')}` : `Game over — ${w[0] ?? 'nobody'} wins!`;
  });

  const lastSummary = $derived.by(() => {
    if (!lastDone) return '';
    const hits = lastDone.reports
      .filter((r) => SHIP_TYPES.some((t) => r.hits[t] > 0))
      .map((r) => `${nameOf(r.player)} ${SHIP_TYPES.filter((t) => r.hits[t] > 0).map((t) => `${t}×${r.hits[t]}`).join(' ')}`);
    const n = lastDone.cells.length;
    return `Turn ${lastDone.n} · ${nameOf(lastDone.shooter)} fired ${n} shot${n === 1 ? '' : 's'}: ${hits.length ? hits.join(' · ') : 'no hits'}`;
  });

  // ------------------------------------------------------------ side effects

  // Forget an identity the server no longer knows (removed from the lobby). Only trust
  // a state from the stream opened with this token: it was sent after the join, while
  // a state from the earlier spectator stream may predate it.
  $effect(() => {
    if (
      gs && local && gsToken === local.token && gs.phase === 'lobby' &&
      !gs.players.some((p) => p.id === local!.playerId)
    ) {
      clearLocal(code);
      local = null;
    }
  });

  // The host changed the board size: keep my ships where they still fit (same row and
  // column) and drop the rest. The server has un-readied everyone, so confirm again.
  $effect(() => {
    if (!gs || !local || gs.phase !== 'lobby') return;
    const from = local.size ?? DEFAULT_SIZE;
    if (from === gs.size) return;
    const placed = SHIP_TYPES.some((t) => local!.ships[t]?.length);
    const { ships, dropped } = resizeShips(local.ships, from, gs.size);
    local.ships = ships;
    local.size = gs.size;
    local.salt = null;
    persist();
    anchor = null;
    dragStart = null;
    const next = SHIP_TYPES.find((t) => !ships[t]?.length);
    if (next) selected = next;
    if (placed) {
      const lost = dropped.map((t) => SHIP_NAME[t].toLowerCase());
      notice =
        `The board is now ${gs.size}×${gs.size}. ` +
        (lost.length
          ? `Your ${lost.join(', ')} ${lost.length === 1 ? 'no longer fits' : 'no longer fit'} and must be placed again; the rest stayed put. `
          : 'Your ships stayed where they were. ') +
        'Confirm your placement again.';
    }
  });

  // Pending shots only make sense while it's my turn.
  $effect(() => {
    if (!myTurn && pending.length) pending = [];
  });

  // Report my hits automatically: no decision is involved.
  $effect(() => {
    if (!gs || !me || !local?.salt || boardMismatch) return;
    if (gs.phase !== 'playing' || gs.turnPhase !== 'reporting' || !gs.pendingReports.includes(me.id)) return;
    const t = gs.turns[gs.turns.length - 1];
    if (reportedTurn === t.n) return;
    reportedTurn = t.n;
    const hits = computeHits(local.ships, t.cells);
    api.report(code, local.token, t.n, hits).catch((e) => {
      error = `Hit report failed (${e.message}); retrying…`;
      setTimeout(() => (reportedTurn = 0), 3000);
    });
  });

  // Submit my board for verification as soon as I'm out of the game (the server keeps it
  // hidden until the game ends), or at the end otherwise. Revealing early means others can
  // still verify me if I close the tab after being sunk.
  $effect(() => {
    if (!gs || !me || me.revealed || !local?.salt || boardMismatch) return;
    const out = gs.phase === 'playing' && (me.eliminated || me.kicked);
    if (gs.phase !== 'finished' && !out) return;
    if (revealState !== 'idle') return;
    revealState = 'sent';
    api.reveal(code, local.token, local.salt, local.ships).catch((e) => {
      error = `Reveal failed: ${e.message}`;
      revealState = 'failed';
    });
  });

  // Buzz the phone when my turn comes round (where the browser supports it).
  let wasMyTurn: boolean | null = null;
  $effect(() => {
    const t = myTurn;
    if (t && wasMyTurn === false) navigator.vibrate?.([200, 100, 200]);
    wasMyTurn = t;
  });

  // ------------------------------------------------------------ actions

  async function run(fn: () => Promise<unknown>) {
    busy = true;
    error = '';
    try {
      await fn();
    } catch (e) {
      error = (e as Error).message;
    } finally {
      busy = false;
    }
  }

  function persist() {
    if (local) saveLocal($state.snapshot(local) as LocalGame);
  }

  /** Sends a join whose token is already saved, so it can be retried safely. */
  async function sendJoin(p: { name: string; token: string }) {
    const r = await api.join(code, p.name, p.token);
    local = { code, playerId: r.playerId, token: r.token, ships: {}, size: gs?.size ?? DEFAULT_SIZE, salt: null };
    persist();
    clearPending(code);
  }

  function join(ev: SubmitEvent) {
    ev.preventDefault();
    run(async () => {
      const name = joinName.trim();
      localStorage.setItem('stn:name', name);
      // Reuse the token of an earlier attempt: if that one reached the server, this gets the seat back.
      const p = { name, token: loadPending(code)?.token ?? newToken() };
      savePending(code, p);
      await sendJoin(p);
    });
  }

  // A join whose reply never arrived (reload, network drop): finish it now.
  // svelte-ignore state_referenced_locally
  const unfinished = local ? null : loadPending(code);
  if (unfinished) {
    busy = true;
    sendJoin(unfinished)
      .catch((e) => {
        // The server answered (name taken by someone else, game started…): that seat isn't ours.
        // On a network error keep the token for the next attempt.
        if (e instanceof ApiError) clearPending(code);
      })
      .finally(() => (busy = false));
  }

  function setShips(ships: Ships) {
    if (!local) return;
    local.ships = ships;
    persist();
    const next = SHIP_TYPES.find((t) => !ships[t]?.length);
    if (next) selected = next;
  }

  function placeShip(from: number, toward: number) {
    const cells = shipFrom(from, toward, SHIP_LEN[selected], size);
    if (!cells) {
      error = `The ${SHIP_NAME[selected].toLowerCase()} must run along a row, column or diagonal and stay on the grid`;
      return;
    }
    const others = SHIP_TYPES.filter((t) => t !== selected).flatMap((t) => myShips[t] ?? []);
    if (cells.some((c) => others.includes(c))) {
      error = 'Your ships cannot share a cell';
      return;
    }
    error = '';
    setShips({ ...myShips, [selected]: cells });
  }

  function onDown(c: number) {
    downCell = c;
    noteStart = notesFor !== null && noteTool === 'line' ? c : null;
    if (!placing) return;
    const t = shipAt(myShips, c);
    if (anchor === null && t) {
      // Tap a placed ship to pick it up again.
      const { [t]: _, ...rest } = myShips;
      setShips(rest);
      selected = t;
      dragStart = null;
      return;
    }
    dragStart = c;
  }

  function onUp(c: number) {
    if (placing) {
      if (dragStart === null) return;
      if (c !== dragStart) {
        placeShip(dragStart, c);
        anchor = null;
      } else if (anchor === null) {
        anchor = c;
      } else if (anchor === c) {
        anchor = null;
      } else {
        placeShip(anchor, c);
        anchor = null;
      }
      dragStart = null;
      return;
    }
    if (notesFor !== null) {
      const start = noteStart;
      noteStart = null;
      if (noteTool === 'line' && start !== null && start !== c) {
        const end = snapLine(start, c, size);
        if (end !== start) editNotes((n) => addLine(n, start, end));
        downCell = null;
        return;
      }
      if (noteTool !== 'line' && downCell === c) {
        downCell = null;
        editNotes((n) => (noteTool === 'erase' ? eraseAt(n, c, size) : toggleMark(n, c, noteTool as 'x' | '?')));
        return;
      }
    }
    if (downCell !== c) return;
    downCell = null;
    if (myTurn && !shotTurn.has(c)) {
      if (pending.includes(c)) pending = pending.filter((x) => x !== c);
      else if (pending.length < gs!.shotsAllowed) pending = [...pending, c];
      else error = `You only have ${gs!.shotsAllowed} shot${gs!.shotsAllowed === 1 ? '' : 's'} this turn`;
      return;
    }
    const n = shotTurn.get(c);
    if (n !== undefined) toggleHighlight(n);
  }

  function editNotes(fn: (n: Notes) => Notes) {
    if (notesFor === null) return;
    notes = { ...notes, [notesFor]: fn(notes[notesFor] ?? emptyNotes()) };
    saveNotes(code, $state.snapshot(notes) as AllNotes);
  }

  function toggleNotes(id: number) {
    notesFor = notesFor === id ? null : id;
    noteTool = 'line';
    noteStart = null;
  }

  function clearNotesFor() {
    if (notesFor === null || !confirm(`Clear all your notes on ${nameOf(notesFor)}?`)) return;
    editNotes(() => emptyNotes());
  }

  function toggleHighlight(n: number) {
    highlightTurn = highlightTurn === n ? null : n;
  }

  function confirmPlacement() {
    const err = validateFleet(myShips, size);
    if (err) {
      error = err;
      return;
    }
    run(async () => {
      const salt = randomSalt();
      local!.salt = salt;
      const z = size;
      local!.size = z;
      persist(); // save the secret before telling the server about it
      await api.ready(code, local!.token, commitmentOf(myShips, salt, z), z);
    });
  }

  function changeSettings(v: Required<Settings>) {
    if (!gs || !local) return;
    if (v.size !== gs.size) {
      const ready = gs.players.some((p) => p.ready);
      const msg =
        `Change the board to ${v.size}×${v.size}?` +
        (ready ? ' Everyone will have to confirm their placement again; ships that no longer fit must be re-placed.' : '');
      if (!confirm(msg)) return;
    }
    run(() => api.settings(code, local!.token, v));
  }

  function editPlacement() {
    run(async () => {
      await api.ready(code, local!.token, null);
      local!.salt = null;
      persist();
    });
  }

  function fire() {
    run(async () => {
      await api.shots(code, local!.token, pending);
      pending = [];
    });
  }

  function effectiveOffline(p: PlayerState) {
    return p.online ? 0 : p.offlineSecs + Math.floor((now - receivedAt) / 1000);
  }

  function canKick(p: PlayerState): boolean {
    if (!gs || !me || p.id === me.id) return false;
    if (gs.phase === 'lobby') return isHost;
    if (gs.phase !== 'playing' || p.eliminated || p.kicked) return false;
    if (isHost) return true;
    return !me.eliminated && !me.kicked && effectiveOffline(p) >= 60;
  }

  function kick(p: PlayerState) {
    const what = gs?.phase === 'lobby' ? 'Remove' : 'Eliminate';
    if (!confirm(`${what} ${p.name}?`)) return;
    run(() => api.kick(code, local!.token, p.id));
  }

  function leave() {
    if (!confirm('Leave this game?')) return;
    run(async () => {
      await api.kick(code, local!.token, local!.playerId);
      clearLocal(code);
      local = null;
    });
  }

  async function onImport(ev: Event) {
    const input = ev.currentTarget as HTMLInputElement;
    const file = input.files?.[0];
    input.value = '';
    if (!file) return;
    try {
      local = await importLocal(file, code);
      notes = loadNotes(code);
      reportedTurn = 0;
      revealState = 'idle';
      error = '';
    } catch (e) {
      error = (e as Error).message;
    }
  }

  let copied = $state(false);
  function copyLink() {
    navigator.clipboard?.writeText(shareUrl).then(() => {
      copied = true;
      setTimeout(() => (copied = false), 2000);
    });
  }

  let footOpen = $state(false);

  const shareUrl = $derived(`${location.origin}/g/${code}`);
</script>

<svelte:window onpointerup={() => (noteStart = null)} />

{#if notFound}
  <p class="error">No game with code <b>{code}</b>. It may have expired.</p>
  <p><a href="/">Back to the lobby</a></p>
{:else if !gs}
  <p>Loading game {code}…</p>
{:else}
  <header class="statusbar" class:mine={myTurn} class:over={gs.phase === 'finished'}>
    <a class="home" href="/" title="Sink the Navy — home" aria-label="Home">⚓</a>
    <span class="status">{status}</span>
    {#if !connected}<span class="conn" title="Reconnecting…">offline</span>{/if}
  </header>

  {#if error}
    <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
    <p class="error" role="alert" onclick={() => (error = '')}>{error}</p>
  {/if}

  {#if notice}
    <div class="warn notice">
      <span>{notice}</span>
      <button class="link" onclick={() => (notice = '')}>dismiss</button>
    </div>
  {/if}

  {#if boardMismatch}
    <div class="warn">
      This browser doesn't have the ship placement you committed to, so it can't report your hits. Restore
      it from your backup file:
      <label class="filebtn">Restore backup<input type="file" accept=".json" onchange={onImport} /></label>
    </div>
  {/if}

  {#if gs.phase === 'lobby'}
    <div class="panel tools">
      <SettingsPicker
        size={gs.size}
        turnOrder={gs.turnOrder}
        readonly={!isHost}
        disabled={busy}
        onchange={changeSettings}
      />
    </div>
  {/if}

  {#if gs.phase === 'lobby' && !local}
    <form class="panel join" onsubmit={join}>
      <label>Your name <input bind:value={joinName} maxlength="20" required autocomplete="nickname" /></label>
      <button class="primary" type="submit" disabled={busy || !joinName.trim()}>Join game</button>
    </form>
  {:else if !local}
    <div class="panel tools row">
      <span>You're watching this game.</span>
      <label class="filebtn small">Restore a backup<input type="file" accept=".json" onchange={onImport} /></label>
      <Help label="About watching">
        Anyone with the link can watch. If you were playing in another browser, restore the backup file you
        downloaded there to take your seat here.
      </Help>
    </div>
  {/if}

  {#if placing}
    <div class="panel tools">
      <div class="palette" role="radiogroup" aria-label="Ship to place">
        {#each SHIP_TYPES as t}
          <button
            role="radio"
            aria-checked={selected === t}
            aria-label="{SHIP_NAME[t]} ({SHIP_LEN[t]})"
            title="{SHIP_NAME[t]} ({SHIP_LEN[t]})"
            class:sel={selected === t}
            class:done={!!myShips[t]?.length}
            onclick={() => { selected = t; anchor = null; }}
          >
            <b>{t}</b><span class="long">&nbsp;· {SHIP_NAME[t]}</span> {SHIP_LEN[t]}{myShips[t]?.length ? ' ✓' : ''}
          </button>
        {/each}
      </div>
      <div class="buttons">
        <button onclick={() => setShips(randomFleet(size))}>Random</button>
        <button onclick={() => setShips({})}>Clear</button>
        <button class="primary" onclick={confirmPlacement} disabled={busy || validateFleet(myShips, size) !== null}>
          Confirm placement
        </button>
        <Help label="How to place ships">
          Placing the <b>{SHIP_NAME[selected].toLowerCase()}</b> ({SHIP_LEN[selected]} cells): drag from one end in
          its direction, or tap one end then another cell along the line. Ships may run along a row, column or
          diagonal. Tap a placed ship to pick it up again.
        </Help>
      </div>
    </div>
  {/if}

  {#if gs.phase === 'lobby' && me?.ready}
    <div class="panel tools row">
      {#if isHost}
        <button
          class="primary"
          onclick={() => run(() => api.start(code, local!.token))}
          disabled={busy || gs.players.length < 2 || gs.players.some((p) => !p.ready)}
        >
          Start game
        </button>
      {:else}
        <span>Waiting for {nameOf(gs.hostId)} to start.</span>
      {/if}
      <button onclick={editPlacement} disabled={busy}>Change my placement</button>
    </div>
  {/if}

  {#if myTurn}
    <div class="panel tools fire">
      <span>Shots: {pending.length} / {gs.shotsAllowed} {pending.length ? '— ' + pending.map(cellLabel).join(', ') : ''}</span>
      <div class="buttons">
        <button class="primary" disabled={busy || pending.length !== gs.shotsAllowed} onclick={fire}>
          Fire {gs.shotsAllowed} shot{gs.shotsAllowed === 1 ? '' : 's'}
        </button>
        <Help label="How to fire">
          Tap empty cells to aim; tap an aimed cell again to un-aim. You get one shot for each ship you still
          have afloat. Each navy then reports how many shots hit each of its ships, but not which cells.
        </Help>
      </div>
    </div>
  {/if}

  {#if notesFor !== null}
    <div class="panel tools notes" style:--nc={noteColor(notesFor)}>
      <div class="notes-head">
        <span>Notes on <b class="who">{nameOf(notesFor)}</b></span>
        <div class="palette" role="radiogroup" aria-label="Note tool">
          {#each NOTE_TOOLS as [t, text]}
            <button role="radio" aria-checked={noteTool === t} class:sel={noteTool === t} onclick={() => (noteTool = t)}>
              {text}
            </button>
          {/each}
        </div>
        <div class="buttons">
          <button onclick={clearNotesFor} disabled={!hasNotes(notes[notesFor])}>Clear all</button>
          <button class="primary" onclick={() => toggleNotes(notesFor!)}>Done</button>
          <Help label="How notes work">
            {#if noteTool === 'line'}
              Drag across the grid to draw a line; a tap still works as usual.
            {:else if noteTool === 'erase'}
              Tap a mark or a line to erase it.
            {:else}
              Tap a cell to mark it; tap again to remove the mark.
            {/if}
            Notes are private and stay in this browser.
          </Help>
        </div>
      </div>
    </div>
  {/if}

  <Grid
    {size}
    {cells}
    {placing}
    drawing={notesFor !== null}
    notes={noteLayers}
    {notePreview}
    clickable={myTurn || shotTurn.size > 0 || notesFor !== null}
    ondown={onDown}
    onup={onUp}
    onhover={(c) => (hover = c)}
  />

  <div class="cards">
    {#each cardOrder as p (p.id)}
      <div class="card-wrap">
        <NavyCard
          player={p}
          seat={seat.get(p.id) ?? null}
          isMe={p.id === me?.id}
          isHost={p.id === gs.hostId}
          isShooter={gs.phase === 'playing' && p.id === gs.currentPlayerId}
          isWinner={gs.winners.includes(p.id)}
          recentTurn={recentTurn}
          {highlightTurn}
          verification={verifications.get(p.id) ?? null}
          canKick={canKick(p)}
          showingBoard={boardOf === p.id}
          noteColor={canNote(p) ? noteColor(p.id) : null}
          notesActive={notesFor === p.id}
          hasNotes={hasNotes(notes[p.id])}
          onnotes={() => toggleNotes(p.id)}
          onturn={toggleHighlight}
          onkick={() => kick(p)}
          ontoggleboard={() => (boardOf = boardOf === p.id ? null : p.id)}
        />
        {#if gs.phase === 'lobby'}
          <div class="ready" class:yes={p.ready}>{p.ready ? 'ships placed' : 'placing ships…'}</div>
        {/if}
      </div>
    {/each}
  </div>

  <div class="foot-spacer" aria-hidden="true"></div>

  <footer class="gamefoot" class:open={footOpen}>
    {#if footOpen}
      <div class="drawer">
        {#if gs.phase !== 'lobby'}
          <div class="row">
            {#if local}<label class="check"><input type="checkbox" bind:checked={showMine} /> show my ships</label>{/if}
            {#if gs.players.some((p) => canNote(p) && hasNotes(notes[p.id]))}
              <label class="check"><input type="checkbox" bind:checked={showAllNotes} /> show notes on everyone</label>
            {/if}
          </div>
        {/if}
        {#if gs.phase !== 'lobby'}
          <div class="muted">
            Board {gs.size}×{gs.size} · {gs.turnOrder === 'snake' ? 'snake-draft' : 'standard'} turn order
          </div>
        {/if}
        <div class="share">
          Invite with code <b class="bigcode">{gs.code}</b> or link <a href={shareUrl}>{shareUrl}</a>
          <button class="small" onclick={copyLink}>{copied ? 'copied' : 'copy'}</button>
        </div>
        {#if local?.salt}
          <div class="backup">
            <span>Your board is stored only in this browser; keep a backup to play from elsewhere.</span>
            <span class="buttons">
              <button class="small" onclick={() => local && exportLocal($state.snapshot(local) as LocalGame)}>Download backup</button>
              <label class="filebtn small">Restore backup<input type="file" accept=".json" onchange={onImport} /></label>
            </span>
          </div>
        {/if}
        {#if gs.turns.length}
          <div class="history">
            <b>Turn history</b> <span class="muted">(tap a turn to highlight its shots)</span>
            <ol>
              {#each [...gs.turns].reverse() as t (t.n)}
                <li>
                  <button class="link" onclick={() => toggleHighlight(t.n)}>Turn {t.n}</button>
                  {nameOf(t.shooter)}: {t.cells.map(cellLabel).join(', ')} —
                  {#if !t.done}
                    <i>reporting…</i>
                  {:else}
                    {@const h = t.reports.filter((r) => SHIP_TYPES.some((k) => r.hits[k] > 0))}
                    {h.length
                      ? h.map((r) => `${nameOf(r.player)} ${SHIP_TYPES.filter((k) => r.hits[k]).map((k) => `${k}×${r.hits[k]}`).join(' ')}`).join('; ')
                      : 'no hits'}
                  {/if}
                </li>
              {/each}
            </ol>
          </div>
        {/if}
        {#if me && gs.phase === 'lobby'}
          <div><button class="small" onclick={leave} disabled={busy}>Leave game</button></div>
        {/if}
      </div>
    {/if}
    <div class="bar">
      {#if highlightTurn !== null}
        <button class="summary hl" onclick={() => (highlightTurn = null)}>Turn {highlightTurn} highlighted ✕</button>
      {:else if lastSummary}
        <button class="summary" onclick={() => toggleHighlight(recentTurn)}>{lastSummary}</button>
      {:else}
        <span class="summary">
          Game <b class="bigcode">{gs.code}</b>
          {#if gs.phase === 'lobby'}<button class="small" onclick={copyLink}>{copied ? 'link copied' : 'copy link'}</button>{/if}
        </span>
      {/if}
      <button class="more" aria-expanded={footOpen} aria-label={footOpen ? 'Hide game info' : 'Show game info'} onclick={() => (footOpen = !footOpen)}>
        {footOpen ? '▾' : '▴'}
      </button>
    </div>
  </footer>
{/if}
