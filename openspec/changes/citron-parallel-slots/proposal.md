# Change: citron-parallel-slots

## Why

One mutex serializes all decode in Citron (`lib/citron/server.rb:127`); decode = one token per
forward pass (`lib/citron/qwen4_verifier.rb:410`). DFlash2 gains collapse per slot (1 slot +47%,
2 slots +6%; bench 2026-12-19 `strata-bench parallel2-slot.log`). Owner wants maximal delegation
throughput for the local swarm: many agents decoding concurrently, maximal slot utilization.

## What changes

Continuous batching: N=2 decode slots, each 128k KV (total = current 262144-token budget), DFlash2 width 8
per sequence inside the batched pass. First increment = fixed N=2 (grill q4-A); dynamic N by queue
depth (q4-B) is roadmap. Per-slot KV buffer + position cursor; per-slot save/restore timing measured
and logged.

## Impact

- Affected code: `lib/citron/server.rb`, `lib/citron/qwen4_verifier.rb`, `lib/citron/prompt_cache.rb`.
- No VRAM risk: 2×128k = same total KV as today's single 262144 (`docs/disk-kv-cache.md:18-30`).
- Out of scope (separate items): arbiter `/slots/N` twin-gap + per-slot persistence →
  `frodosik/vram-mux` (q5); `/metrics` telemetry.