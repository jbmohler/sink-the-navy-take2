<script lang="ts">
  import Home from './Home.svelte';
  import Game from './Game.svelte';

  let path = $state(location.pathname);
  const match = $derived(/^\/g\/([A-Za-z0-9]{6})\/?$/.exec(path));

  function navigate(to: string) {
    history.pushState(null, '', to);
    path = to;
  }
</script>

<svelte:window onpopstate={() => (path = location.pathname)} />

<main class:game={!!match}>
  {#if !match}<h1><a href="/" onclick={(e) => { e.preventDefault(); navigate('/'); }}>Sink the Navy</a></h1>{/if}
  {#if match}
    {#key match[1].toUpperCase()}
      <Game code={match[1].toUpperCase()} />
    {/key}
  {:else}
    <Home {navigate} />
  {/if}
</main>
