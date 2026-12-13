<script lang="ts">
  import type { Snippet } from 'svelte';

  /** A "?" button that shows its help text in a bubble; tap the bubble or the button to close it. */
  let { children, label = 'Help' }: { children: Snippet; label?: string } = $props();
  let open = $state(false);
</script>

<svelte:window onkeydown={(e) => e.key === 'Escape' && (open = false)} />

<button class="help-btn" class:open aria-label={label} aria-expanded={open} onclick={() => (open = !open)}>?</button>
{#if open}
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
  <div class="help-pop" role="note" onclick={() => (open = false)}>{@render children()}</div>
{/if}

<style>
  .help-btn {
    all: unset;
    box-sizing: border-box;
    flex: none;
    display: inline-flex;
    align-items: center;
    justify-content: center;
    width: 1.6rem;
    height: 1.6rem;
    border-radius: 50%;
    border: 1.5px solid #8a93b8;
    color: #4a5385;
    font-weight: bold;
    font-size: 0.9rem;
    cursor: pointer;
    background: #fff;
  }
  .help-btn.open {
    background: #4a5385;
    border-color: #4a5385;
    color: #fff;
  }
  .help-btn:focus-visible {
    outline: 2px solid #1a2fd6;
    outline-offset: 1px;
  }
  /* Positioned against the nearest positioned ancestor (panels, header, footer). */
  .help-pop {
    position: absolute;
    left: 0.4rem;
    right: 0.4rem;
    top: calc(100% + 0.3rem);
    z-index: 30;
    background: #2b3050;
    color: #fff;
    font-size: 0.85rem;
    font-weight: normal;
    line-height: 1.4;
    padding: 0.6rem 0.8rem;
    border-radius: 8px;
    box-shadow: 0 4px 14px rgba(0, 0, 0, 0.25);
    cursor: pointer;
    text-align: left;
  }
</style>
