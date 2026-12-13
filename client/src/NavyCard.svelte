<script lang="ts">
  import { SHIP_LEN, SHIP_NAME, SHIP_TYPES } from './lib/game.ts';
  import type { Verification } from './lib/game.ts';
  import type { PlayerState } from './lib/api.ts';

  let {
    player,
    seat = null,
    isMe = false,
    isHost = false,
    isShooter = false,
    isWinner = false,
    recentTurn = 0,
    highlightTurn = null,
    verification = null,
    canKick = false,
    showingBoard = false,
    noteColor = null,
    notesActive = false,
    hasNotes = false,
    onnotes,
    onturn,
    onkick,
    ontoggleboard,
  }: {
    player: PlayerState;
    /** Position in the turn order (1-based). */
    seat?: number | null;
    isMe?: boolean;
    isHost?: boolean;
    isShooter?: boolean;
    isWinner?: boolean;
    recentTurn?: number;
    highlightTurn?: number | null;
    verification?: Verification | null;
    canKick?: boolean;
    showingBoard?: boolean;
    /** Set when I can draw notes about this player. */
    noteColor?: string | null;
    notesActive?: boolean;
    hasNotes?: boolean;
    onnotes?: () => void;
    onturn?: (n: number) => void;
    onkick?: () => void;
    ontoggleboard?: () => void;
  } = $props();

  const out = $derived(player.eliminated || player.kicked);
</script>

<div
  class="card"
  class:me={isMe}
  class:out
  class:shooter={isShooter}
  class:winner={isWinner}
  class:noting={notesActive}
  style:--nc={noteColor}
>
  <div class="name" title={player.online ? 'online' : 'offline'}>
    {#if seat !== null}<span class="seat">{seat}</span>{/if}
    <span class="dot" class:online={player.online}></span>
    {#if noteColor}
      <button
        class="nm notes-btn"
        aria-pressed={notesActive}
        title={notesActive ? 'Stop drawing notes' : `Draw notes about ${player.name}`}
        onclick={onnotes}
      >{player.name} <span class="pen" class:has={hasNotes}>✎</span></button>
    {:else}
      <span class="nm">{player.name}</span>
    {/if}
    {#if isMe}<span class="tag">you</span>{/if}
    {#if isHost}<span class="tag" title="Host">host</span>{/if}
    {#if isWinner}<span class="tag win">winner</span>{/if}
  </div>
  {#each SHIP_TYPES as t}
    {@const hits = player.hits[t] ?? []}
    {@const sunk = hits.length >= SHIP_LEN[t]}
    <div class="row" class:sunk title={SHIP_NAME[t] + (sunk ? ' — sunk' : '')}>
      {#each Array(SHIP_LEN[t]) as _, i}
        <span class="slot">
          <span class="letter">{t}</span><button
            class="num"
            class:recent={hits[i] === recentTurn}
            class:hl={hits[i] !== undefined && hits[i] === highlightTurn}
            disabled={hits[i] === undefined}
            onclick={() => hits[i] !== undefined && onturn?.(hits[i])}>{hits[i] ?? ''}</button
          >
        </span>
      {/each}
    </div>
  {/each}
  <div class="foot">
    {#if player.kicked}
      <span class="status">removed</span>
    {:else if player.eliminated}
      <span class="status">sunk on turn {player.eliminatedTurn}</span>
    {:else if isShooter}
      <span class="status firing">firing</span>
    {/if}
    {#if verification?.status === 'ok'}
      <span class="verify ok" title="Board matches commitment and every hit report">✓ verified</span>
    {:else if verification?.status === 'bad'}
      <span class="verify bad" title={verification.problems.join('\n')}>⚠ {verification.problems.length} problem(s)</span>
    {:else if verification?.status === 'pending'}
      <span class="verify">awaiting reveal</span>
    {/if}
    {#if player.reveal && !isMe}
      <button class="link" onclick={ontoggleboard}>{showingBoard ? 'hide board' : 'show board'}</button>
    {/if}
    {#if canKick}
      <button class="link danger" onclick={onkick}>remove</button>
    {/if}
  </div>
  {#if verification?.status === 'bad'}
    <ul class="problems">
      {#each verification.problems as p}<li>{p}</li>{/each}
    </ul>
  {/if}
</div>

<style>
  .card {
    font-family: 'DejaVu Sans Mono', 'Liberation Mono', Menlo, monospace;
    font-size: 0.9rem;
    padding: 0.3rem 0.4rem 0.4rem;
    min-width: 0;
    border-radius: 6px;
    border: 1px solid transparent;
  }
  .card.me {
    background: #f6f8ff;
  }
  .card.shooter {
    border-color: #e05a00;
  }
  .card.winner {
    border-color: #1a8f2a;
    background: #f0fbf1;
  }
  .card.out {
    opacity: 0.55;
  }
  .card.noting {
    border-color: var(--nc);
    box-shadow: 0 0 0 2px var(--nc);
    opacity: 1;
  }
  .notes-btn {
    all: unset;
    cursor: pointer;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .notes-btn:focus-visible {
    outline: 2px solid var(--nc);
  }
  .pen {
    font-weight: normal;
    color: var(--nc);
    opacity: 0.45;
  }
  .pen.has,
  .card.noting .pen {
    opacity: 1;
  }
  .name {
    display: flex;
    align-items: center;
    gap: 0.35rem;
    border-bottom: 1.5px solid #000;
    padding-bottom: 2px;
    margin-bottom: 0.3rem;
    min-height: 1.4rem;
    min-width: 0;
    font-family: 'Liberation Sans', Arial, sans-serif;
    font-weight: bold;
  }
  .seat {
    font-size: 0.75em;
    font-weight: normal;
    color: #888;
    flex: none;
  }
  .nm,
  .notes-btn {
    min-width: 0;
  }
  .nm {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .dot {
    width: 0.5rem;
    height: 0.5rem;
    border-radius: 50%;
    background: #bbb;
    flex: none;
  }
  .dot.online {
    background: #2fae4a;
  }
  .tag {
    font-size: 0.7rem;
    font-weight: normal;
    flex: none;
    background: #e6e6e6;
    border-radius: 3px;
    padding: 0 0.3rem;
  }
  .tag.win {
    background: #1a8f2a;
    color: #fff;
  }
  .row {
    position: relative;
    display: flex;
    width: max-content;
    gap: 0.2em;
    line-height: 1.6;
  }
  /* Sunk ship: a line sweeps across the row and the letters fade (à la a completed task). */
  .row .letter {
    transition: color 0.4s ease 0.2s;
  }
  .row.sunk .letter {
    color: #9a9a9a;
  }
  .row.sunk::after {
    content: '';
    position: absolute;
    left: -0.15rem;
    right: -0.15rem;
    top: 50%;
    height: 2px;
    margin-top: -1px;
    border-radius: 1px;
    background: #c62828;
    transform-origin: left center;
    animation: strike 0.45s cubic-bezier(0.4, 0, 0.2, 1) both;
    pointer-events: none;
  }
  @keyframes strike {
    from { transform: scaleX(0); }
    to { transform: scaleX(1); }
  }
  .slot {
    display: inline-flex;
    align-items: center;
    gap: 2px;
  }
  /* Fixed-height box so empty and filled underscores line up. */
  .num {
    all: unset;
    box-sizing: border-box;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    min-width: 1.4em;
    height: 1.3em;
    border-bottom: 1px solid #000;
    font-size: 0.85em;
    line-height: 1;
    cursor: pointer;
  }
  .num:disabled {
    cursor: default;
  }
  .num.recent {
    background: #ff8a7a;
    font-weight: bold;
  }
  .num.hl {
    background: #ffe94d;
  }
  .foot {
    display: flex;
    flex-wrap: wrap;
    gap: 0.5rem;
    margin-top: 0.3rem;
    font-size: 0.75rem;
    font-family: 'Liberation Sans', Arial, sans-serif;
    min-height: 1rem;
  }
  .status.firing {
    color: #c23b00;
    font-weight: bold;
  }
  .verify.ok {
    color: #1a8f2a;
  }
  .verify.bad {
    color: #b00020;
    font-weight: bold;
  }
  .link {
    all: unset;
    color: #1a2fd6;
    text-decoration: underline;
    cursor: pointer;
  }
  .link.danger {
    color: #b00020;
  }
  .problems {
    margin: 0.2rem 0 0;
    padding-left: 1rem;
    font-size: 0.7rem;
    color: #b00020;
    font-family: 'Liberation Sans', Arial, sans-serif;
  }
</style>
