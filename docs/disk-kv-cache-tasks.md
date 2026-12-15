# Disk KV-cache — Phase 1 task cards

Spec: `docs/disk-kv-cache-roadmap.md` (first release = scope **B**, then iterate to C).
Base: `feat/disk-kv-cache` (HEAD 4e8204b). Worktree `.worktrees/disk-kv-cache-phase1`,
branch `feat/disk-kv-cache-phase1`. Hard constraint: **lossless only** — no
compression of KV or snapshots; correctness over disk space.

## Environment / Verify

- Ruby 3.3.8 + native extension live in `citron-deps`; activate with
  `source /home/«redacted:secret-source»/git/citron-deps/env.sh`.
- The worktree has no `build/` (gitignored); `build/citron-native` is symlinked to the
  main checkout's build so `native.rb` resolves. Native .so was built for Ruby 3.3 (ABI-ok).
- Per-card Verify (host-only, no GPU needed): `ruby test/disk_cache_test.rb`,
  `ruby test/prompt_cache_test.rb`, and `ruby test/server_test.rb` for server changes.
  GPU-dependent specs (`native_test`, `looped_test`, `phase_sampling_test`,
  `workspace_shader_test`) are out of scope for the storage track.

## Card 1 — Explicit lossless session encoder (roadmap step 1, q1=B)

Replace `Marshal` in `save_session` / `restore_session` with an explicit, type-tagged
lossless binary codec; bump the session magic to a v2 tag. Checksum deferred (q1).
The codec must round-trip the binary GPU snapshots exactly (lossless).
Verify: `disk_cache_test.rb`, `prompt_cache_test.rb` round-trip + rejection cases.

## Card 2 — Checkpoint table on disk (roadmap step 2, q3=B)

Persist the `PromptCache` checkpoint table (`@checkpoints`) so turn-boundary
checkpoints survive a model swap, instead of living only in RAM.

## Card 3 — Split packaging + checkpoint metadata (roadmap steps 3-4, q6=B, q9=A)

A session-state file plus one file per checkpoint, named by token position. Each
checkpoint file carries session key, token position and timestamp, so vram-mux can
score model-agnostically without a Citron API.

## Card 4 — Incremental save + manifest (roadmap step 5, q5=C, q7=B)

Append-only KV chunks with a small atomically-updated manifest/index as the commit
point, so a save does not rewrite the whole KV and a crash leaves a consistent state.

## Card 5 — vram-mux end-to-end (roadmap step 6, q4, q10=B)

Wire save/restore through the existing `/slots/0` protocol so vram-mux can save and
restore a conversation across a model swap.

## Deferred (Phase 2/3, per roadmap)

vram-mux scoring/eviction within the ~80 GB budget (Phase 2); sampling decoupling and
a checkpoint index API (Phase 3).