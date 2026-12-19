<script lang="ts" module>
  import type { ShipType } from './lib/game.ts';

  export interface CellView {
    /** My own ship in this cell. */
    ship?: ShipType | null;
    /** Turn number of the shot in this cell. */
    shot?: number;
    /** A shot on one of my ships (I know my own hits). */
    hitMine?: boolean;
    /** My pending (not yet fired) shot, labelled with the upcoming turn. */
    pending?: number;
    /** Highlighted turn (click on a shot / card number). */
    highlight?: boolean;
    /** Shot in the most recent completed turn. */
    recent?: boolean;
    /** Placement preview. */
    preview?: 'ok' | 'bad';
    anchor?: boolean;
    /** Another player's revealed ship (after the game). */
    overlay?: ShipType | null;
  }

  /** One opponent's notes as drawn on the grid. */
  export interface NoteLayer {
    id: number;
    color: string;
    lines: [number, number][];
    marks: Record<string, 'x' | '?'>;
    /** Drawn faintly (another opponent's notes in the background). */
    faint?: boolean;
  }
</script>

<script lang="ts">
  import { COLS, colOf, label, rowOf } from './lib/game.ts';

  let {
    size,
    cells,
    placing = false,
    clickable = false,
    drawing = false,
    notes = [],
    notePreview = null,
    ondown,
    onup,
    onhover,
  }: {
    /** Cells per side. */
    size: number;
    cells: CellView[];
    placing?: boolean;
    clickable?: boolean;
    /** Drags draw notes: keep touch drags from scrolling the page. */
    drawing?: boolean;
    notes?: NoteLayer[];
    notePreview?: { a: number; b: number; color: string } | null;
    ondown?: (c: number) => void;
    onup?: (c: number) => void;
    onhover?: (c: number | null) => void;
  } = $props();

  const idx = $derived([...Array(size).keys()]);
  /** Heavy zone lines 4 cells in from each edge. */
  const zones = $derived(`M4 0V${size}M${size - 4} 0V${size}M0 4H${size}M0 ${size - 4}H${size}`);
  /** Cell center in the SVG's cell coordinates. */
  const cx = (c: number) => colOf(c, size) + 0.5;
  const cy = (c: number) => rowOf(c, size) + 0.5;

  function cellFrom(e: PointerEvent): number | null {
    const el = document.elementFromPoint(e.clientX, e.clientY)?.closest('[data-cell]') as HTMLElement | null;
    return el ? Number(el.dataset.cell) : null;
  }

  function down(e: PointerEvent) {
    if (e.button !== 0) return;
    // Let pointermove/up reach the cell under the finger rather than the first one.
    (e.target as Element).releasePointerCapture?.(e.pointerId);
    const c = cellFrom(e);
    if (c !== null) ondown?.(c);
  }
  function up(e: PointerEvent) {
    const c = cellFrom(e);
    if (c !== null) onup?.(c);
  }
  function move(e: PointerEvent) {
    onhover?.(cellFrom(e));
  }
</script>

<div class="grid-wrap" style:--n={size}>
  <div class="labels cols top">{#each idx as c}<span>{COLS[c]}</span>{/each}</div>
  <div class="labels rows left">{#each idx as r}<span>{r + 1}</span>{/each}</div>
  <div
    class="board"
    class:placing
    class:drawing
    class:clickable
    role="grid"
    tabindex="-1"
    onpointerdown={down}
    onpointerup={up}
    onpointermove={move}
    onpointerleave={() => onhover?.(null)}
  >
    {#each cells as v, c}
      <div
        class="cell"
        data-cell={c}
        title={label(c, size)}
        class:hl={v.highlight}
        class:recent={v.recent && !v.highlight}
        class:hit-mine={v.hitMine}
        class:pending={v.pending !== undefined}
        class:prev-ok={v.preview === 'ok'}
        class:prev-bad={v.preview === 'bad'}
        class:anchor={v.anchor}
        class:overlay={!!v.overlay}
      >
        {#if v.ship}<span class="ship">{v.ship}</span>{/if}
        {#if v.overlay}<span class="ship ov">{v.overlay}</span>{/if}
        {#if v.shot !== undefined}
          <span class="shot">{v.shot}</span>
        {:else if v.pending !== undefined}
          <span class="shot">{v.pending}</span>
        {/if}
      </div>
    {/each}
    <svg class="zones" viewBox="0 0 {size} {size}" preserveAspectRatio="none" aria-hidden="true">
      <path d={zones} />
    </svg>
    {#if notes.length || notePreview}
      <svg class="notes" viewBox="0 0 {size} {size}" aria-hidden="true">
        {#each notes as layer (layer.id)}
          <g class:faint={layer.faint} style:--c={layer.color}>
            {#each layer.lines as [a, b]}
              <line class="ln" x1={cx(a)} y1={cy(a)} x2={cx(b)} y2={cy(b)} />
            {/each}
            {#each Object.entries(layer.marks) as [k, kind] (k)}
              {@const x = cx(Number(k))}
              {@const y = cy(Number(k))}
              {#if kind === 'x'}
                <path class="mk" d="M{x - 0.32} {y - 0.32}L{x + 0.32} {y + 0.32}M{x + 0.32} {y - 0.32}L{x - 0.32} {y + 0.32}" />
              {:else}
                <circle class="mk" cx={x} cy={y} r="0.36" />
                <text class="q" {x} y={y + 0.02}>?</text>
              {/if}
            {/each}
          </g>
        {/each}
        {#if notePreview}
          {@const { a, b } = notePreview}
          <g class="preview" style:--c={notePreview.color}>
            <line class="ln" x1={cx(a)} y1={cy(a)} x2={cx(b)} y2={cy(b)} />
          </g>
        {/if}
      </svg>
    {/if}
  </div>
  <div class="labels rows right">{#each idx as r}<span>{r + 1}</span>{/each}</div>
  <div class="labels cols bottom">{#each idx as c}<span>{COLS[c]}</span>{/each}</div>
</div>

<style>
  .grid-wrap {
    --cell: min(2.4rem, calc((100vw - 2rem) / (var(--n) + 2)));
    display: grid;
    grid-template-columns: var(--cell) calc(var(--cell) * var(--n)) var(--cell);
    grid-template-rows: var(--cell) calc(var(--cell) * var(--n)) var(--cell);
    width: max-content;
    margin: 0 auto;
    font-family: 'Liberation Serif', 'Times New Roman', Times, serif;
    user-select: none;
    -webkit-user-select: none;
  }
  .labels {
    display: grid;
    font-size: calc(var(--cell) * 0.5);
  }
  .labels span {
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .cols {
    grid-template-columns: repeat(var(--n), var(--cell));
    grid-column: 2;
  }
  .rows {
    grid-template-rows: repeat(var(--n), var(--cell));
    grid-row: 2;
  }
  .top { grid-row: 1; }
  .bottom { grid-row: 3; }
  .left { grid-column: 1; }
  .right { grid-column: 3; }

  .board {
    grid-column: 2;
    grid-row: 2;
    position: relative;
    display: grid;
    grid-template-columns: repeat(var(--n), var(--cell));
    grid-template-rows: repeat(var(--n), var(--cell));
    border-top: 1px solid #000;
    border-left: 1px solid #000;
    background: #fff;
    outline: none;
  }
  .board.placing,
  .board.drawing {
    touch-action: none;
  }
  .board.placing .cell,
  .board.clickable .cell {
    cursor: pointer;
  }
  .cell {
    position: relative;
    border-right: 1px solid #000;
    border-bottom: 1px solid #000;
    display: flex;
    align-items: center;
    justify-content: center;
    box-sizing: border-box;
  }
  .ship {
    position: absolute;
    top: 1px;
    left: 2px;
    font-family: 'DejaVu Sans Mono', 'Liberation Mono', monospace;
    font-size: calc(var(--cell) * 0.34);
    font-weight: bold;
    color: #0b57d0;
    line-height: 1;
  }
  .ship.ov {
    left: auto;
    right: 2px;
    color: #b0006a;
    font-weight: bold;
  }
  .cell.overlay {
    background: #fbe3f1;
  }
  .shot {
    font-family: 'Liberation Sans', Arial, sans-serif;
    font-weight: bold;
    font-size: calc(var(--cell) * 0.42);
  }
  .cell.hit-mine {
    background: #ffd6d0;
  }
  .cell.recent {
    background: #9fbaff;
    box-shadow: inset 0 0 0 2px #2448d8;
  }
  .cell.hit-mine.recent {
    background: #ff8a7a;
    box-shadow: inset 0 0 0 2px #c62828;
  }
  .cell.hl {
    background: #ffe94d;
  }
  .cell.pending {
    background: #ffefe0;
    color: #c23b00;
    box-shadow: inset 0 0 0 2px #e05a00;
  }
  .cell.prev-ok {
    background: #cfe8cf;
  }
  .cell.prev-bad {
    background: #f4c7c7;
  }
  .cell.anchor {
    box-shadow: inset 0 0 0 2px #1a7f1a;
  }
  .zones {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    pointer-events: none;
    overflow: visible;
  }
  .zones path {
    stroke: #1a2fd6;
    stroke-width: 3px;
    vector-effect: non-scaling-stroke;
    fill: none;
  }
  .notes {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    pointer-events: none;
  }
  .notes g {
    stroke: var(--c);
    fill: none;
    stroke-linecap: round;
  }
  .notes .ln {
    stroke-width: 0.3;
    stroke-opacity: 0.5;
  }
  .notes .mk {
    stroke-width: 0.09;
  }
  .notes .q {
    fill: var(--c);
    stroke: none;
    font: bold 0.5px 'Liberation Sans', Arial, sans-serif;
    text-anchor: middle;
    dominant-baseline: central;
  }
  .notes g.faint {
    opacity: 0.35;
  }
  .notes g.preview .ln {
    stroke-opacity: 0.8;
    stroke-dasharray: 0.3 0.25;
    stroke-width: 0.22;
  }
</style>
