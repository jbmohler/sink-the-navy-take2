<script lang="ts">
  import { api, type TurnOrder } from './lib/api.ts';
  import { DEFAULT_SIZE } from './lib/game.ts';
  import SettingsPicker from './SettingsPicker.svelte';

  let { navigate }: { navigate: (to: string) => void } = $props();

  let code = $state('');
  let error = $state('');
  let busy = $state(false);
  let size = $state(DEFAULT_SIZE);
  let turnOrder = $state<TurnOrder>('standard');

  async function create() {
    busy = true;
    error = '';
    try {
      const { code } = await api.create({ size, turnOrder });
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
    A battleship game for 2–12 players on one shared grid. Everyone hides a battleship, cruiser,
    destroyer and submarine, then takes turns firing one shot per ship still afloat. Hits are
    reported by ship type only — and your board never leaves your browser.
  </p>

  <div class="panel newgame">
    <h2>New game</h2>
    <p>Start a game and share its code with the other players.</p>
    <SettingsPicker {size} {turnOrder} onchange={(v) => ({ size, turnOrder } = v)} />
    <button class="primary create" onclick={create} disabled={busy}>Create game</button>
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
