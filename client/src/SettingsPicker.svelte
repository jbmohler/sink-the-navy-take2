<script lang="ts">
  import Help from './Help.svelte';
  import { BOARD_SIZES } from './lib/game.ts';
  import type { TurnOrder } from './lib/api.ts';

  /** Board size and turn order: editable for the host (or on the home page), read-only otherwise. */
  let {
    size,
    turnOrder,
    readonly = false,
    disabled = false,
    onchange,
  }: {
    size: number;
    turnOrder: TurnOrder;
    readonly?: boolean;
    disabled?: boolean;
    onchange?: (s: { size: number; turnOrder: TurnOrder }) => void;
  } = $props();

  const ORDERS: [TurnOrder, string][] = [['standard', 'Standard'], ['snake', 'Snake draft']];
  const sizeName = $derived(BOARD_SIZES.find((b) => b.size === size)?.name ?? '');
</script>

<div class="settings" class:readonly>
  {#if readonly}
    <span>Board <b>{sizeName} {size}×{size}</b></span>
    <span>Turn order <b>{turnOrder === 'snake' ? 'snake draft' : 'standard'}</b></span>
  {:else}
    <div class="seg" role="radiogroup" aria-label="Board size">
      <span class="lbl">Board</span>
      {#each BOARD_SIZES as b}
        <button
          class="round"
          role="radio"
          aria-checked={size === b.size}
          aria-label="{b.name} {b.size}×{b.size}"
          title="{b.name} {b.size}×{b.size}"
          class:sel={size === b.size}
          {disabled}
          onclick={() => size !== b.size && onchange?.({ size: b.size, turnOrder })}
        >
          {b.short}
        </button>
      {/each}
      <span class="dim">{sizeName} {size}×{size}</span>
    </div>
    <div class="seg" role="radiogroup" aria-label="Turn order">
      <span class="lbl">Turn order</span>
      {#each ORDERS as [o, text]}
        <button
          role="radio"
          aria-checked={turnOrder === o}
          class:sel={turnOrder === o}
          {disabled}
          onclick={() => turnOrder !== o && onchange?.({ size, turnOrder: o })}
        >
          {text}
        </button>
      {/each}
      {@render help()}
    </div>
  {/if}
  {#if readonly}{@render help()}{/if}
</div>

{#snippet help()}
  <Help label="About game settings">
    <b>Board:</b> small 12×12, medium 14×14 or large 16×16. Any size takes 2–12 players; a bigger board
    leaves more room when there are many navies.<br />
    <b>Turn order:</b> seats are drawn at random when the game starts. Standard goes round and round: 1, 2,
    3, 1, 2, 3… Snake draft reverses at each end, so the player at each end shoots twice in a row: 1, 2, 3,
    3, 2, 1, 1, 2…
    {#if !readonly}<br />In the lobby the host can still change these until the game starts.{/if}
  </Help>
{/snippet}

<style>
  /* Editable: one row per setting. Read-only: a single wrapping line. */
  .settings {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 0.6rem;
  }
  .settings.readonly {
    flex-direction: row;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.4rem 1rem;
  }
  .seg {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 0.3rem;
  }
  .lbl {
    font-size: 0.85rem;
    color: #555;
    min-width: 4.6rem;
  }
  .seg button.round {
    width: 2.2rem;
    height: 2.2rem;
    padding: 0;
    border-radius: 50%;
    font-weight: bold;
  }
  .dim {
    font-size: 0.85rem;
    color: #666;
    margin-left: 0.2rem;
  }
  .seg button {
    padding: 0.25rem 0.55rem;
  }
  .seg button.sel {
    border-color: #1a2fd6;
    box-shadow: 0 0 0 2px #1a2fd6 inset;
    background: #eef0ff;
  }
</style>
