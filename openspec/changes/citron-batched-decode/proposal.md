# Change: citron-batched-decode

Stacked on `citron-parallel-slots` (PR #2, commit f2efb93): the slot layer multiplexes
conversations but device work stays serialized, so aggregate throughput does not scale
with slot count (measured 2026-12-24: ~450-490 tok/s aggregate flat for 1..6 streams,
per-stream ~620 tok/s; findings.md in `citron-parallel-slots`).

## Why

Slots give each conversation a dedicated KV region and cursor, but every round still
runs as a separate single-sequence forward: one verify pass (width W rows) per
conversation, serialized by the graph mutex. GPU aggregate is bound by the number of
dispatched rows per pass, not by slot count. The only way to raise aggregate tok/s is
to put more sequences' rows into one forward — batched decode.

## What changes

Batched verification pass over N sequences: one target forward covering N×W rows
(per-row KV base offset into the per-slot regions, per-row position), per-sequence
accept/commit. DFlash2 drafting stays per-sequence (draft model is small; its cost is
secondary — see `RELATIVE_COST` in `lib/citron/dflash2.rb:11`).

Phased, measurement-first (see tasks.md): Phase 1 measures where round time actually
goes (draft / verify / commit) and GPU utilization per dispatch before committing to
the shader surgery. Phases 2-4 implement batched verify, then bench N=2 vs N=1
aggregate with single-stream regression guard.

## Impact

- Affected code: `shaders/attention_tile.comp` (per-row KV base), `lib/citron/graph.rb`
  (N×W row assembly, KV layout), `lib/citron/qwen4_verifier.rb` (per-sequence
  position/rope/commit), `lib/citron/prompt_cache.rb` (batched round loop).
- High regression risk on the working single-stream path: every phase keeps the host
  suite green plus a GPU single-stream parity check (620 tok/s reference).
- Out of scope: continuous batching admission control (new arrivals mid-batch),
  draft-model batching, arbiter changes.