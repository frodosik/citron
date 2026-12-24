# Findings: citron-batched-decode (code reconnaissance, 2026-12-24)

Change: `citron-batched-decode` · Stacked on `citron-parallel-slots` (f2efb93)

## What already exists (favourable)

1. **Per-row positions**: `Qwen4Verifier#forward` writes a position array
   `(@position...@position+ids.size)` into every graph's `@position` word
   (`lib/citron/qwen4_verifier.rb:432-436`). Multi-row forwards already run for
   verify widths 2..8 (prebuilt schedules `@verify[width]`, `WIDTH_MODES`,
   `lib/citron/qwen4_verifier.rb:139-166`).
2. **Multi-token parameter machinery**: `shaders/decode.comp` PROMPT/STRIDED paths
   take a `TokenParams parameters[]` array with per-token strides — the graph already
   expresses per-token parameter variation within one dispatch.
3. **Per-slot KV regions**: the parallel-slots layer defines per-slot capacity and
   cursors (`lib/citron/slots.rb`); KV transfer helpers exist
   (`Graph#transfer_kv`, `#each_kv`, `kv_bytes`).
4. **Round cost buckets already measured**: `DFlash2.decode` returns
   `elapsed[:inject_and_draft] / [:verify] / [:commit]` (`lib/citron/dflash2.rb:64-104`);
   `Graph#gpu_times`/`#gpu_ticks` expose per-dispatch GPU ms.

## What is missing (the surgery)

1. **Per-row KV base offset** — the core blocker. Attention addresses KV as
   `base=(cache_position(pos)*p.kvheads+kvhead)*p.dim` with a single cache base per
   graph (`shaders/attention_tile.comp:64,85,105,117`; cache written by
   `Graph#write_attention_cache`, `lib/citron/graph.rb:374-379`). N sequences need
   row→sequence→region-base addressing: shader change plus a per-row base table.
2. **Per-sequence rope** — `rope_position` is the single `@position` word
   (`lib/citron/graph.rb:278`); rope applied via op 5 with one position per dispatch
   group. N sequences need per-row rope positions (and per-sequence rotary history —
   `RotaryPositions` is per-verifier).
3. **Per-sequence recurrent (DeltaNet) state + commit** — state snapshots
   (`@prefix_states`), `COMMIT_MODES` and `recurrent_commit` operate on single state
   regions (`lib/citron/qwen4_verifier.rb:58-72,204-227`). N sequences need N state
   copies and per-sequence accepted-row commit.
4. **Per-sequence embedding history** — penalty history, langfix phase,
   `@embedding.advance_history` are single-stream (`qwen4_verifier.rb:402-405`).
5. **Accept/commit per sequence** — `verify`/`commit` assume one pending
   verification (`@pending`, `qwen4_verifier.rb:376-408`); batched round needs
   per-sequence pending state and per-sequence accept results.
6. **DFlash2 propose loop is Ruby-serial** (`(width-1).times`,
   `lib/citron/dflash2.rb:112`) — per-sequence drafting is acceptable for the first
   increment; batching drafts is a later optimisation.

## Hypothesis to test in Phase 1 (before any surgery)

Aggregate tok/s is bound by rows-per-dispatch GPU utilization: a W=8 verify pass may
underutilize the 7900 XTX, so N×W rows in one pass should raise aggregate toward the
matmul-bound ceiling. Phase 1 measures the round-time breakdown and dispatch utilization
to confirm or kill this before touching shaders. If utilization is already high, the
change is not worth its regression risk and the finding goes back to the PO.

## Risk register

- Shader edits to `attention_tile.comp` affect every attention dispatch (single-stream
  path included) — regression guard: GPU single-stream parity (~620 tok/s reference,
  2026-12-24 sweep) + full host suite after every phase.
- KV layout change interacts with disk session persistence (`slot-save-path`,
  `Graph#transfer_kv` byte layout) — per-slot regions must keep the existing
  position-indexed layout so saves/restores stay compatible.
- `@pending` single-verification assumption: batched rounds must not interleave with
  prefill/step of the same sequence.