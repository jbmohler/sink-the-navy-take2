<script lang="ts">
  import { api } from './lib/api.ts';

  let { navigate }: { navigate: (to: string) => void } = $props();

  let code = $state('');
  let error = $state('');
  let busy = $state(false);

  async function create() {
    busy = true;
    error = '';
    try {
      const { code } = await api.create();
      navigate(`/g/${code}`);
    } catch (e) {
      error = (e as Error).message;
    } finally {
      busy = false;
    }
  }

  async function join(ev: SubmitEvent) {
    ev.preventDefault();
    const c = code.trim().toUpperCase();
    if (!/^[A-Z0-9]{6}$/.test(c)) {
      error = 'A game code is 6 letters/digits';
      return;
    }
    try {
      await api.state(c);
      navigate(`/g/${c}`);
    } catch (e) {
      error = (e as Error).message;
    }
  }
</script>

<section class="home">
  <p class="lede">
    A battleship game for 2–8 players on one shared 14×14 grid. Everyone hides a battleship, cruiser,
    destroyer and submarine, then takes turns firing one shot per ship still afloat. Hits are
    reported by ship type only — and your board never leaves your browser.
  </p>

  <div class="panel">
    <h2>New game</h2>
    <p>Start a game and share its code with the other players.</p>
    <button class="primary" onclick={create} disabled={busy}>Create game</button>
  </div>

  <form class="panel" onsubmit={join}>
    <h2>Join a game</h2>
    <label>
      Game code
      <input
        bind:value={code}
        maxlength="6"
        autocapitalize="characters"
        autocomplete="off"
        spellcheck="false"
        placeholder="ABC234"
        class="code-input"
      />
    </label>
    <button type="submit">Join</button>
  </form>

  {#if error}<p class="error">{error}</p>{/if}
</section>
