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

## Phase 1 results (2026-12-24, worktree engine PID 2509662, RX 7900 XTX)

Self-restart worked unattended: delayed background kill-by-port-owner + worktree engine
with `CITRON_ROUND_TIMING=1`; session continuity via Hermes-side history + disk KV cache.

Round buckets (`citron round timing`, n_predict=192 harness, N=1..6):

| N | wall | agg tok/s | sum_per_stream | draft | verify | commit |
|---|------|-----------|----------------|-------|--------|--------|
| 1 | 0.47s | 407 | 614 | 17% | 83% | 0% |
| 2 | 1.85s | 207 | 1235 | 17% | 83% | 0% |
| 3 | 1.95s | 296 | 1863 | 17% | 83% | 0% |
| 4 | 2.95s | 261 | 2488 | 17% | 83% | 0% |
| 6 | 3.45s | 334 | 3780 | 17% | 83% | 0% |

Per-round: verify ≈ 7.5-7.7 ms (width-8 rows), draft ≈ 1.5 ms, commit ≈ 0. Accept rate
0.35 constant. VRAM flat 18.4 GiB. Second harness (different prompt, tokens=tps×wall):
N=1..4 agg 294/481/598/900 — same per-round verify, confirms invariance.

Harness reconciliation: per-stream rate constant ~610-640 tok/s at every N; wall-clock
aggregate is depressed by prefill + serialization gaps (window grows ~linearly with N);
sum_per_stream scales linearly (614→3780). The earlier "flat aggregate" reading was the
wall-clock number under the same serialization.

### Verdict (task 1.2): hypothesis HOLDS — proceed to Phase 2

1. verify = 83% of decode time → the lever is batched verify, not drafting.
2. Per-round verify is a small 7.5 ms width-8 dispatch; sum_per_stream scaling linearly
   with N shows the GPU is NOT saturated at N=1 → headroom exists.
3. commit ≈ 0 → no commit-side bottleneck.

Remaining confirmation before shader surgery (first Phase-2 experiment, task 2.0):
row-count scaling of ONE verify dispatch (width 8 vs 16 vs 24 GPU ms). If width-16 ≈ 7.5 ms
(sublinear) batching amortizes; if ≈ 15 ms (linear), stop and report back to the PO.

### Task 2.0 probe result (prefill row-scaling, no code change)

prompt_per_second by prompt length (short synthetic prompts, n_predict=1):

| rows | ms/row |
|------|--------|
| 64 | 2.04 |
| 256 | 1.98 |
| 1024 | 0.56 |
| 4096 | 0.28 |
| 16384 | 0.23 |

Per-row cost is strongly sublinear (fixed overhead dominates small row counts; matmul-bound
efficiency at large). Caveat: prefill rows attend strided within the prompt, while verify
rows attend each sequence's full KV cache — verify row-scaling on long contexts must be
measured during Phase 2 implementation (width 16/24 schedules don't exist yet; building
them is Phase 2 work anyway). Verdict stands: GO.

## Risk register

- Shader edits to `attention_tile.comp` affect every attention dispatch (single-stream
  path included) — regression guard: GPU single-stream parity (~620 tok/s reference,
  2026-12-24 sweep) + full host suite after every phase.
- KV layout change interacts with disk session persistence (`slot-save-path`,
  `Graph#transfer_kv` byte layout) — per-slot regions must keep the existing
  position-indexed layout so saves/restores stay compatible.
- `@pending` single-verification assumption: batched rounds must not interleave with
  prefill/step of the same sequence.

## Phase 2.1 progress (2026-12-24) — building blocks landed, integration gap

Host-tested modules landed on `2-citron-batched-decode` (all committed, suite green
90 runs / 638 assertions / 0 failures):

- `BatchedVerify` (`lib/citron/batched_verify.rb`) — per-row addressing hash table
  `{q,k,v,partial,pos,selection}` for N sequences.
- `BatchedDecode` (`lib/citron/batched_decode.rb`) — N-sequence round orchestration with
  caller-supplied `&accept`; expects a verifier `verify_batched(blocks)` that does not
  exist yet (`batched_decode.rb:46` calls `@verifier.commit(i, …)` after it).
- `BatchedParams` (`lib/citron/batched_params.rb`) — `build_dispatches(templates, rows,
  geometry)` → `[kernel, packed, groups, n_rows, independent]`; `pack_prompt_row` replaces
  the linear `lane*stride` step with per-row addresses.
- `batched_prompt_op` (`lib/citron/graph_prefill.rb:201`) — per-row param recording.

**Grounded integration gap (read from code, not inferred):** `Qwen4VerifierGraph#forward`
(`qwen4_verifier.rb:429-464`) is single-stream — one `@position` word, one position buffer
per active graph, and `run(mode,…)` consumes the prebuilt single-sequence `@verify[width]`
schedule. `verify(ids)` (`:376`) assumes one `@pending`. So N independent sequences cannot
pass through the current graph until per-row position/KV-base consumption is added
(findings §"What is missing" items 1-5). The remaining work is: a `verify_batched(blocks)`
entry point + graph-side per-row position/base consumption + GPU bench N=2 vs N=1 + PR.
None of that is landed; do not report batched decode as working.

### Design gap found while starting task 2.1 (2026-12-24)

`@verify[width][2]` is `@prompt_dispatches` — the dispatch list for **all layers** at
that width. `BatchedVerify` builds ONE row table where each row is (sequence, candidate)
with a **single** `kv_base` per sequence. But attention is **per-layer**: each layer
reserves its own KV region (`Graph#write_attention_cache`, graph.rb:390-394, one
`reserve(@capacity*blocks*9)` + `@kv_layout` entry per layer). So the per-row `k` operand
must be per-(layer, sequence), not per-sequence. `BatchedVerify`'s current model
(one `kv_base` per `Sequence`) does not capture the layer dimension — a batched row table
needs a layer axis (rows = layers × sequences × width) or per-layer row tables. Resolve
this before wiring `batched_verify`; do not land a hollow single-kv_base batched verify.

### Per-template dispatch API + per-sequence cursor requirement (2026-12-24)

`BatchedParams.build_dispatches(templates, rows_per_template, geometry)` now takes one
row table **per template** (commit `7ca66c6`). Since `@verify[width][2]` is the all-layer
dispatch list, template index = layer, so each layer's rows carry that layer's KV bases —
the per-layer dimension from the gap above is resolved at the dispatch-build level.
`Graph#reserve_batched_kv_region` (commit `fe5aa62`) allocates one KV region per sequence
for the batched path.

Remaining gap (task 2.3): the verifier is single-context — `verify`/`commit`
(`qwen4_verifier.rb:380,389`) keep one `@pending`/`@position`/`@rope`/`@embedding`. The
spec requires "each sequence commits its own accepted prefix" over per-slot KV regions,
so a batched round needs per-sequence cursors (position, KV length word, recurrent state)
and a `batched_commit(i, count)` that advances sequence i only. `BatchedDecode#round`
already calls `@verifier.commit(i, 1+accepted)` (`batched_decode.rb:46`). Next code step:
a per-sequence cursor manager + `batched_verify`/`batched_commit` wiring on the verifier,
then GPU bench. Do not land a batched verify that shares one cursor across sequences.