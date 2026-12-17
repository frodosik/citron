# Upstream vision + file cache: integration into feat/disk-kv-cache

## Summary

Citron's `feat/disk-kv-cache` branch adds durable session persistence (named session files,
append-only KV log, typed codec, `/slots/0` save/restore through the vram-mux arbiter).
Upstream `kazuho/citron` `origin/main` has since added vision (mmproj encoding + multimodal
RoPE, commits `33e70db`, `0b57cfc`, `ee2e7d6`) and a file-backed parked-session cache
(`5abb2c3`, `b89bab8`). The two efforts overlap in `prompt_cache.rb`, `server.rb`,
`bin/citron` and flag surface; a test merge (`git merge-tree`) shows 4 conflicts. This grill
settled how to integrate: merge upstream into the branch, unify PromptCache into one storage
engine, extend the session payload with rotary positions and prepared image embeddings, and
publish a decoupled persistence-core PR upstream afterwards.

## Terms

- **parked session** — a session evicted from RAM but restorable under a byte budget;
  upstream keeps it in unlinked TMPDIR files via `SpillFile` (`5abb2c3`).
  Avoid: "cache entry", "swap file".
- **turn-boundary checkpoint** — our mechanism: KV state persisted at each turn boundary
  beside the session file (`4cbd942`). Avoid: "snapshot".
- **session file** — named file with manifest + fingerprint; save/restore via
  `POST /slots/0` (vram-mux slot protocol). Avoid: "state file".
- **negative image token** — upstream's per-image token IDs (negative, unique per image and
  index) so prompt reuse compares images by content (`33e70db`).

## Why

In the user's words: upstream "нещодавно додав підтримку vision і мб ще якісь покращення —
глянь детальніше. Але треба дослідити як це інтегрувати з нашими змінами" and "Розкажи що
саме перетинається з нашими змінами і в кого зроблено мудріше". The grill compared the two
persistence designs axis by axis and turned the comparison into four integration decisions.

## Decisions

### D1 (Q1) — Merge strategy: merge `origin/main` into `feat/disk-kv-cache`

Decision: **A — merge**, not rebase, not manual port. The branch is already pushed to
`fork/feat/disk-kv-cache`; merge resolves the 4 conflicts once and rewrites no history.
Plus (from the user's send #2): after the merge, publish the branch as an improvement PR
describing the pain it fixes (see D4).

| Option | Pros (top) | Cons (top) | Price | Outcome |
|---|---|---|---|---|
| **A merge** | no force-push; conflicts once; our 10 commits intact | merge commit, mixed history | dirtier history, reverse-merge to revert | **chosen** |
| B rebase | linear history | force-push to pushed branch; conflicts per commit | force-push, repeated resolution | lost: breaks tracking copies |
| C new branch + manual port | clean upstream base | port ~1196 lines by hand; two stacks | manual port, deferred decisions | lost: more work than 4 conflicts |

### D2 (Q2) — Unify PromptCache: one storage engine, not two layers

Decision: **A — one class**: upstream's `SpillFile`/`park`/`trim_parked` as the storage
engine, our `save_session`/`restore_session`/manifest/replay_kv on top as the persistence
API. One state means one serialization format for parked and durable saves.

Axis-by-axis comparison (who is smarter per axis):

| Axis | Ours (feat/disk-kv-cache) | Upstream (5abb2c3, b89bab8) | Smarter |
|---|---|---|---|
| Purpose | durable persistence across restarts (/slots/0) | in-process eviction under budget | complementary — both needed |
| Format | SessionCodec: type-tagged, lossless, no Marshal | SpillFile: raw slot bytes in TMPDIR | ours (decode never instantiates arbitrary objects) |
| Crash consistency | append-only log + commit point (`a42ed77`) | unlinked file, loss acceptable | ours |
| Rotary positions | not covered — codec predates the (t,h,w) split | resync fix `b89bab8` with test | theirs |
| Budget/flags | `--cache-ram` (RAM only) | `--cache-size` covers files, `--cache-storage` | theirs |
| Tests | disk_cache, session_codec, slot_e2e | prompt_spill (168 lines) | both suites stay |

Rejected: B (two layers — snapshot() returns RAM parts or spill slots; wrapper breaks
silently on upstream refactors), C (keep ours — duplicates eviction logic upstream keeps
evolving, and image-aware reuse still had to merge).

### D3 (Q3) — Session payload for vision: positions + prepared embeddings in the file

Decision: **B — persist rotary (t,h,w) positions and prepared image embeddings in the
session file** (user's choice over the rec). Positions are mandatory: upstream split them
from KV slots and `b89bab8` fixed the real failure "rotary positions out of step" on
restore. Embeddings-in-file buys exact restore identity and instant restore without re-
encoding; the cost is file size (~width x 4 bytes per image token) — mitigate with the
budget/trim logic from D2.

Rejected: A (image bytes + re-encode via mtmd on restore — compact files, but CPU cost per
restore and embedding-mismatch risk), C (defer vision persistence — loses the point of the
disk cache for vision sessions).

### D4 (Q4) — Improvement PR scope: decoupled persistence core

Decision: **A — propose the persistence core upstream** (append-only KV log + typed codec +
turn-boundary checkpoints), decoupled from vram-mux; `/slots/0` as an optional server
option. Upstream merges external PRs (#10-#18) and its FAQ invites AI-assisted forks.

Rejected: B (full stack with vram-mux /slots/0 — dead code for upstream, high rejection
risk), C (no PR — fork drifts, FAQ invitation unused).

## Verified facts

- Test merge (`git merge-tree --write-tree HEAD origin/main`): conflicts in `bin/citron`,
  `lib/citron/prompt_cache.rb`, `lib/citron/server.rb`, `test/server_test.rb`;
  `lib/citron/graph.rb`, `lib/citron/qwen4_verifier.rb`, `README.md` auto-merge.
- `--model-id` duplicated: ours `f242ad5`, upstream `a22c70d`/`67d4e1c` — adopt upstream.
- Flag migration: ours `--cache-ram` [[bin/citron:65]] -> upstream `--cache-size` +
  `--cache-storage` (`5abb2c3`).
- Vision commits: `33e70db` (mmproj encoding, multimodal RoPE, negative image tokens,
  `--mmproj` + data-URL parts), `0b57cfc` (GGUF projector mapping, pinned mtmd-mmap branch
  of kazuho/llama.cpp), `ee2e7d6` (README).
- Upstream mtmd models include `qwen2vl.cpp`, `qwen3vl.cpp`, `siglip.cpp` — no qwen4 vision
  class; `LLM_ARCH_QWEN4EXP` exists in llama.cpp's arch table. mmproj compatibility for
  qwen4exp is unverified.
- Our persistence entry points: [[lib/citron/prompt_cache.rb:67]] `save_session`,
  [[lib/citron/prompt_cache.rb:128]] `restore_session`, [[lib/citron/prompt_cache.rb:360-409]]
  `replay_kv`/`persist_checkpoints`/`load_checkpoints`, [[lib/citron/server.rb:191-213]]
  `/slots/0` save/restore, [[lib/citron/session_codec.rb:1-16]] typed codec.

## Risks

- Embeddings-in-file (D3=B): session files grow ~width x 4 bytes per image token; a vision-
  heavy session can outgrow RAM budgets — wire into `--cache-size`/trim accounting.
- Positions: codec must persist and resync (t,h,w) tensors; without it, restored sessions
  fail like `b89bab8`'s "rotary positions out of step".
- mmproj: RESOLVED post-grill — ISTA BF16 projector prepared at `/home/user/models/mmproj/mmproj-Qwen4-35B-A3B-BF16.gguf` (902,822,048 B, sha256 93d26db1c905ea7fe0635cd85ff7622c477b94dc5d6fbe3f9926a14ad123d69a); `clip.projector_type=qwen3vl_merger`, projection_dim 2048 = `qwen4exp.embedding_length`; the Qwen4 tower is an unmodified Qwen3-VL ViT (`deps/llama.cpp/conversion/qwen4exp.py:290-291`), so no qwen4vl class is needed. The local `mmproj-Qwen3.8-Flash-Next-Q8_0.gguf` is INCOMPATIBLE (projection_dim 2560). mmproj VRAM cost on the citron path is 0 (`use_gpu=false`, 861 MiB file-backed mmap).
- DFlash2: RESOLVED post-e2e (2026-12-17, @infra) — the vision turn ran with the draft
  on: coherent answer, no corruption; speculation stays on for vision turns.
- Flag rename `--cache-ram` -> `--cache-size` breaks existing scripts/docs.

## Deferred

- DFlash2 + vision turn interaction: resolved 2026-12-17 by the e2e run (draft on, clean);
  reopens only if a future draft change corrupts vision turns.
- D3 implementation: shipped in the follow-up commit (Images#save_entries/#restore +
  session metadata `images:`); vision sessions now persist prepared embeddings and
  rotary offsets, restore needs no re-encode.
- mmproj selection: resolved 2026-12-17 (ISTA BF16, see Risks); reopens only if the projector fails mtmd load.

## Open threads

- Q2 thread (what integration unlocks / PR idea) — resolved by D3/D4: unlocks vision
  sessions surviving arbiter swaps; PR proceeds as decoupled core.

## Sources

- Upstream commits: `33e70db`, `0b57cfc`, `ee2e7d6` (vision); `5abb2c3`, `b89bab8`
  (file cache, positions); `a22c70d`/`67d4e1c` (--model-id); `a42ed77`, `44f541a`,
  `4cbd942`, `4e8204b`, `f242ad5` (ours).
- Code: [[lib/citron/prompt_cache.rb:67]], [[lib/citron/prompt_cache.rb:128]],
  [[lib/citron/prompt_cache.rb:360-409]], [[lib/citron/server.rb:191-213]],
  [[lib/citron/session_codec.rb:1-16]], [[bin/citron:46-66]].