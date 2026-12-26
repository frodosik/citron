# Implementation plan — issue #1: Citron parallel slots (N=2)

Design ref: `docs/citron-parallel-slots-design.md` (grill 20261219-154647, q1-q6).
Branch: `1-citron-parallel-slots` (base `feat/disk-kv-cache`). Temporary plan — delete after implementation.

## Goal

Continuous batching: N=2 decode slots, each 128k KV (total = current 256k budget), DFlash2 width 8
per sequence inside the batched pass. First increment = fixed N=2 (q4-A); dynamic N (q4-B) is roadmap.

## Steps

1. **Per-slot KV buffer + position cursor** — N independent KV regions, each capped 128k
   (~10.9 KB/token, `docs/disk-kv-cache.md:18-30`); per-slot position/rope cursor.
2. **Batched decode pass over N sequences** — remove single-stream serialization
   (`lib/citron/server.rb:127` mutex; `lib/citron/qwen4_verifier.rb:410` one-token-per-pass);
   batched forward over N sequences (continuous batching, llama.cpp-style).
3. **DFlash2 width 8 per sequence** — N×8 candidates verified in one batched pass
   (`lib/citron/prompt_cache.rb:264-330`); default draft. MTP replaces dflash only if proven better.
4. **Per-slot save/restore timing** — measured and logged per slot at switch
   (save ~1.4 GB / 100k tok ≈ 110 s; multiply for N — log, persist is out of scope here).
5. **Bench N=2 vs N=1** — tok/s documented against `strata-bench parallel2-slot.log` reference;
   VRAM ≤ 25.75 GiB; no regression on single-slot routes.

## Out of scope (separate items)

- Arbiter protocol `/slots/N` twin-gap + conversation→slot mapping + per-slot persistence
  → `frodosik/vram-mux` (q5).
- `/metrics` telemetry (queue-depth/context-length distribution gap recorded in design).

## Acceptance (issue #1)

- N=2 slots each 128k KV, per-slot KV buffer + position cursor; DFlash2 width 8 default;
  per-slot save/restore timing logged; bench N=2 vs N=1 documented, VRAM ≤ 25.75 GiB;
  no single-slot regression.

## Verification

- Before/after per improvement-loop; `strata-bench parallel2-slot.log` reference.

## Risks / unknowns

- DFlash2 gain collapses per slot (+47% at 1 slot → +6% at 2 slots, bench 2026-12-19):
  confirm no tok/s degradation at width 8 in batched N=2 pass (step 5 gate).
- Per-slot persist timing scales ×N — logged only (step 4), persistence lands in vram-mux item.
