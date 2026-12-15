# Disk KV-cache — next-iteration roadmap

Status: decided 2026-12-15 via a grill (10 questions, all settled). Builds on the
working MVP described in `disk-kv-cache.md`. First release scope is **B**, then
iterated to **C** as it is used; sampling decoupling is deferred.

## Settled decisions

| Q | Question | Decision |
|---|----------|----------|
| q1 | Session-file trust model | **B** — replace `Marshal` with an explicit lossless encoder; checksum deferred |
| q2 | Sampling-config flexibility | **C** — decouple sampling from the graph layout (the goal) |
| q3 | On-disk checkpoints | **B** — save the `PromptCache` checkpoint table |
| q4 | Checkpoint management | vram-mux manages the store model-agnostically under its budget (~80 GB): scores freshness/importance, evicts smartly, keeps sessions and the freshest checkpoints of active dialogs for parallel engines/agents |
| q5 | Storage efficiency | **C** — incremental (append-only) save |
| q6 | Checkpoint packaging | **B** — split: a session-state file plus one file per checkpoint |
| q7 | Incremental consistency | **B** — append-only KV + an atomically-updated manifest as the commit point |
| q8 | Sampling-decoupling timing | **C** — defer until after the storage track lands |
| q9 | Checkpoint-to-session association | **A** now — metadata in each checkpoint file; **B** (index API) as a future upgrade |
| q10 | First release scope | **B** — storage foundation + incremental + manifest + vram-mux save/restore end-to-end; then iterate to **C** |

Constraint: **lossless only** — quality over disk space; no lossy compression of
KV or snapshots.

## Phase 1 — MVP (release B)

Goal: vram-mux save/restore works end-to-end on Citron, with a safe and
extensible format.

1. **Explicit lossless encoder** for session metadata/snapshots, replacing
   `Marshal` (q1). Prerequisite for the format work below; addresses the
   "trusted storage only" limit in `disk-kv-cache.md`.
2. **Save the checkpoint table** to disk (q3), so turn-boundary checkpoints
   survive — addresses "no fork/prefix checkpoints on disk yet".
3. **Split packaging**: a session-state file plus one file per checkpoint, named
   by token position (q6).
4. **Checkpoint metadata**: each checkpoint file carries session key, token
   position and timestamp, so vram-mux can score model-agnostically without a
   Citron API (q9=A).
5. **Incremental save + manifest**: append-only KV chunks with a small
   atomically-updated manifest/index as the commit point (q5=C, q7=B).
6. **vram-mux end-to-end**: wire save/restore through the existing `/slots/0`
   protocol (q4, q10=B).

## Phase 2 — iterate to C (as it is used)

Goal: vram-mux manages the checkpoint store (the "C" increment of q10).

- vram-mux scores context importance/freshness and evicts smartly within its
  ~80 GB budget (q4).
- Preserve different sessions and more checkpoints of the freshest/most-active
  dialogs, so parallel model engines, agents and subagents work comfortably (q4).
- Built on the checkpoint metadata from Phase 1, step 4.

## Phase 3 — deferred

- **Sampling decoupling** (q2 goal, q8 timing): rebuild the graph so the KV
  layout is sampling-independent. The deepest change — it rewrites graph
  building (`candidates` is structural; penalties are baked into `penalty_input`).
  Land after storage is stable.
- **Checkpoint index API** (q9=B): a Citron-exposed session/checkpoint index for
  faster scoring and live session info. Future upgrade if the profit justifies it.

## Dependencies and risks

- The encoder (Phase 1, step 1) is a prerequisite for incremental save and the
  manifest (step 5) — both change the file format.
- Checkpoint metadata (step 4) is what makes vram-mux management (Phase 2)
  model-agnostic.
- Sampling decoupling (Phase 3) is independent of storage but the riskiest;
  deferred deliberately.
- Lossless constraint: no compression; space is secondary to correctness.
- Existing limits that remain: single-slot serial save/restore; snapshots are
  still materialized by `snapshot`; model/build identity (a build/format hash is
  a separate hardening item).

## Out of scope

Parked sessions, request RNG state, penalty/request options, and internal prefix
checkpoints beyond the saved checkpoint table (per `disk-kv-cache.md`).