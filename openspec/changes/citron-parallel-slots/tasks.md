# Tasks: citron-parallel-slots

Verify convention: `ruby test/<file>_test.rb` (suite = `rake test`, needs `rake native`).

## 1. Per-slot KV buffer + position cursor

- [x] 1.1 N independent KV regions, each capped 128k (~10.9 KB/token, `docs/disk-kv-cache.md:18-30`)
- [x] 1.2 Per-slot position/rope cursor
- Verify: `ruby test/slot_e2e_test.rb` (extend with per-slot isolation assertions)

## 2. Batched decode pass over N sequences

- [ ] 2.1 Remove single-stream serialization (`lib/citron/server.rb:127` mutex; `lib/citron/qwen4_verifier.rb:410`)
- [ ] 2.2 Batched forward over N sequences (continuous batching, llama.cpp-style)
- Verify: `ruby test/server_test.rb` + new batched-decode test

## 3. DFlash2 width 8 per sequence

- [ ] 3.1 N×8 candidates verified in one batched pass (`lib/citron/prompt_cache.rb:264-330`)
- [x] 3.2 Default draft; MTP replaces dflash only if proven better (deferred)
- Verify: `ruby test/prompt_cache_test.rb`

## 4. Per-slot save/restore timing

- [x] 4.1 Measure and log per-slot save/restore timing at switch (~1.4 GB / 100k tok ≈ 110 s × N)
- Verify: `ruby test/slot_e2e_test.rb` (extend with timing-log-per-slot assertion)

## 5. Bench N=2 vs N=1

- [x] 5.1 Document tok/s against `strata-bench parallel2-slot.log` reference — measured
  concurrency sweep 1..6 streams on the worktree engine, recorded in findings.md
  (aggregate ~450-490 tok/s, GPU-bound; supersedes the old reference-log comparison)
- [x] 5.2 VRAM ≤ 25.75 GiB (measured 18.39 GiB flat across all concurrency levels);
  no regression on single-slot routes (n=1 GPU run + host suite green)
- Verify: bench run logged; single-slot suite green

## Status (build turn, 2026-12-24)

Shipped: `lib/citron/slots.rb` (Slot/SlotPool, N=2, per-slot capacity = budget/N,
position cursor, key affinity, LRU fallback); server `/slots` reports one capped
region per slot, per-slot room enforcement, `total_slots: 2`; PromptCache measures
and logs per-switch save/restore timing (`citron slot switch: ...`); width-8 default
draft pinned by test. Suite: 65 runs, 0 failures (2 GPU-only skips).

GPU verification done (owner restarted the engine from this worktree, :8099):
`/props` total_slots=2, `/slots` two 131072 regions, switch-timing log fires on real
traffic, concurrency sweep 1..6 documented in findings.md. Scaling verdict: aggregate
throughput does not scale with slot count (GPU-bound); 3-4 slots only cut park/restore
churn for >2 concurrent conversations.

Still blocked (shader-level, not GPU availability): 2.1/2.2 graph-level batched
forward — the Vulkan graph is single-stream (one position word, one KV arena per
dispatch), so N sequences in one pass needs shader-level per-row position/KV-region
work; 3.1 (N×8 candidates in one pass) depends on it.

## Out of scope (separate items)

- Arbiter `/slots/N` twin-gap + conversation→slot mapping + per-slot persistence → `frodosik/vram-mux`
- `/metrics` telemetry