# Tasks: citron-batched-decode

Verify convention: `ruby test/<file>_test.rb` (host suite) + GPU single-stream parity
(~620 tok/s reference, 2026-12-24 sweep) after every phase.

## Phase 1 — measurement gate (no surgery yet)

- [x] 1.1 Instrument a real DFlash2 round: elapsed buckets (inject_and_draft /
  verify / commit) + `Graph#gpu_ticks` dispatch utilization at width 8, N=1 and N=2
- [x] 1.2 Verdict: hypothesis HOLDS (verify=83%, small 7.5ms dispatches, GPU headroom)
  — recorded in findings.md; proceed to Phase 2
- [x] 2.0 Row-count scaling probe (prefill ms/row 2.04→0.23 sublinear): GO; direct
  width 16/24 verify measurement folded into Phase 2 implementation
- Verify: measurement log committed; no code behaviour change

## Phase 2 — batched verify over N sequences

- [ ] 2.1 Per-row KV base: attention_tile addressing + per-row base table in graph
  (`write_attention_cache` layout keeps position-indexed per-slot regions)
- [ ] 2.2 Per-row positions + per-sequence rope in the batched round
- [ ] 2.3 Per-sequence recurrent state copies + accepted-row commit
- [ ] 2.4 Batched round loop in prompt_cache: collect N (anchor+proposals), one
  forward, per-sequence accept/commit; `@pending` per sequence
- Verify: `ruby test/prompt_cache_test.rb` + `ruby test/server_test.rb` + new
  batched-verify test; GPU single-stream parity

Phase 2 host-side progress (2026-12-24, all committed, suite green): `BatchedVerify`,
`BatchedParams` (per-template rows), `BatchedLayers` (per-layer KV bases), `BatchedDecode`
(`batched_commit`), `BatchedCursors`; graph `record_batched_prompt_rows` + `@batch_position`
+ `reserve_batched_kv_region`. Remaining for 2.1-2.4: verifier `batched_verify`/`batched_commit`
orchestration (per-seq rope/embedding/recurrent state) + GPU validation.

## Phase 3 — integration with slots

- [ ] 3.1 Batched rounds consume/advance per-slot cursors (slots.rb)
- [ ] 3.2 Park/resume interacts correctly with batched rounds (no mid-round eviction)
- Verify: `ruby test/slot_e2e_test.rb` extended; GPU two-conversation run

## Phase 4 — bench and regression

- [ ] 4.1 Bench N=2 vs N=1 aggregate tok/s (same harness as the 2026-12-24 sweep);
  document in findings.md against the ~450-490 flat baseline
- [ ] 4.2 Single-stream regression: per-stream ~620 tok/s held; VRAM ≤ 25.75 GiB;
  host suite green
- Verify: bench log + suite output committed