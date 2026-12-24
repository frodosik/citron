# Design: citron-parallel-slots

Source: grill session `20261219-154647` (`docs/citron-parallel-slots-design.md`, supersedes
`20261218-171606`). Issue `frodosik/citron#1`.

## Decisions (routine, reversible by config)

- **q1** — target = delegation throughput (swarm); direction = continuous batching (batched decode
  across N sequences, llama.cpp-style).
- **q2** — C: build the full tier now; measurement shrinks to cap/slot sizing, not a build gate.
- **q3** — start with 2 slots × 128k, then add 1–2 more × 128k (128k cap).
- **q4** — A (2 fixed slots, batch N=2) first increment; B (dynamic N by queue depth) roadmap end.
- **q5** — vram-mux session store holds conversation→slot mapping + per-slot persistence; twin-gap
  fix lands there (protocol `/slots/N`) — out of scope for this change.
- **q6** — DFlash2 per sequence inside the batched pass (N×8 candidates); MTP drafter replaces
  dflash only if MTP proves better.

## Key facts

- KV ~10.9 KB/token (`docs/disk-kv-cache.md:18-30`): 2×128k = same total KV as today's single
  262144 — zero VRAM risk; card 24 GiB, ~19.3 GB held by resident swift-citron.
- DFlash2: verifies width 8 in one batched pass — 255-349 tok/s vs 202 ordinary.
- Per-slot persist timing: save ~1.4 GB / 100k tok ≈ 110 s — multiply for N; log only here.

## Acceptance (issue #1)

- N=2 slots each 128k KV, per-slot KV buffer + position cursor; DFlash2 width 8 default;
  per-slot save/restore timing logged; bench N=2 vs N=1 documented, VRAM ≤ 25.75 GiB;
  no single-slot regression.