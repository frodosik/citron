# Citron: parallel slots — speed and parallelism (design decisions)

Grill session `20261219-154647` (supersedes `20261218-171606`).

## Summary

Owner wants maximal optimization for the local swarm: many agents decoding concurrently, maximal
slot utilization, vram-mux keeping the rest in queue. Direction: continuous batching (batched
decode across N sequences). Start with 2 slots × 128k, then add 1–2 more 128k slots. DFlash2 is
kept per sequence inside the batched pass; the MTP drafter replaces dflash if MTP proves better.
Conversation→slot mapping and per-slot persistence live in the vram-mux session store, which
fixes the twin gap (slot 1 never persisted).

## Terms

- **Citron** — own inference engine (Rust native + Vulkan graphs, Ruby server) on home-pc for
  Qwen4-35B-A3B.
- **vram-mux** — gpu-arbiter: proxy+arbiter holding the resident route on the GPU card,
  admitting requests and caching KV sessions to disk.
- **slot** — independent generation stream (own KV region, sampling state, stop/emit). Citron has
  one today.
- **KV-cache** — attention state for the context; ~10.9 KB/token in Citron, stored to disk
  between sessions.
- **DFlash2** — speculative drafter in Citron: verifies width 8 in one batched pass — 255-349
  tok/s vs 202 ordinary.
- **batched decode** — one forward pass over N sequences at once (continuous batching as in
  llama.cpp); amortizes reading weights.
- **delegation** — Hermes agents spawning sons via delegate_task; two sons on one route = two
  parallel streams.
- **resident route** — the model holding the card now; the arbiter swaps cards only between requests.

## Why

- One mutex serializes all decode in Citron (`lib/citron/server.rb:127`); decode = one token per
  forward pass (`lib/citron/qwen4_verifier.rb:410`).
- DFlash2 gains collapse per slot: 1 slot +47% (51.8 vs 35.2 t/s); 2 slots +6% (46.4 vs 43.8),
  and 2-slot DFlash2 (46.4) is worse than 1-slot DFlash2 (51.8) — it does not scale with slots;
  F16 scales 35.2→43.8 (+24%). Bench 2026-12-19 (`strata-bench parallel2-slot.log`).
- KV ~10.9 KB/token (`docs/disk-kv-cache.md:18-30`): 2×128k = same total KV as today's single
  262k — zero VRAM risk; card 24 GiB with ~19.3 GB held by resident swift-citron.
- The arbiter admits concurrent requests to the resident route in arrival order (gpu-arbiter
  `internal/proxy/proxy.go`), but its session store only knows `/slots/0`
  (`internal/engine/citron.go:93`) — the twin gap: slot 1 is never persisted.

## Locked decisions

No question in this session met the durable bar (nothing irreversible with a hidden cost beyond
the reversible build cost); all choices below are routine and reversible by config.

## Routine choices

- **q1** — optimization target = delegation throughput (swarm); direction = continuous batching
  (owner thread: "continious batching те, що нам треба").
- **q2** — C: build the full tier now (owner directive: continuous batching is what we need);
  measurement shrinks to cap/slot sizing, not a build gate.
- **q3** — owner text: start with 2 slots × 128k, then add 1–2 more × 128k (128k cap).
- **q4** — owner text "A, B": A (2 fixed slots, batch N=2) as the first increment, B (dynamic N
  by queue depth) as the roadmap end state.
- **q5** — A: vram-mux session store holds conversation→slot mapping and per-slot persistence;
  twin-gap fix lands there (protocol extension `/slots/N`).
- **q6** — owner text: A (DFlash2 per sequence inside the batched pass, N×8 candidates); the MTP
  drafter replaces dflash if MTP proves better.

## Figures

- [docs/citron-q6-1.svg](citron-q6-1.svg) — tokens/s per config (bench 2026-12-19): DFlash2 gain
  +47% at 1 slot, +6% at 2 slots — collapse per slot; F16 +24% at 2 slots.

## Open follow-ups

- Bench batched pass N=2 with DFlash2 width 8 vs ordinary — confirm no tok/s degradation
  (`lib/citron/prompt_cache.rb:264-330`).
- Measure queue depth and context-length distribution: no live telemetry today — the arbiter
  exposes no `/metrics`, `/requests`, `/stats`, and state.db misses long sessions
  (`collector-window-misses`); source gap recorded.
- Per-slot persist timing at switch: save ~1.4 GB per 100k tokens ≈ 110 s — multiply carefully
  for N slots.