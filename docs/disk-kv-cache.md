# Disk-persisted conversations (KV cache)

Status: **working MVP** in the `feat/disk-kv-cache` branch of this fork. The
server and the vram-mux integration have been exercised on the local Qwen4
35B-A3B / DFlash2 stack.

## Owner's idea

Recorded 2026-12-15:

> "Наскільки складно на своєму форку додати підтримку збереження kv-cache на
> диск, як це з llama.cpp працює?"

Citron already keeps a complete conversation in RAM, but `/v1/unload` releases
it and the next request has to prefill the whole prompt again. The idea is to
persist that same live state to disk and load it back after a model swap — the
Citron equivalent of llama.cpp's sequence-state save/restore and its
`/slots/0?action=save|restore` router API. vram-mux already has the prefix
index, eviction and save/restore orchestration; it only needs a slot protocol
from Citron.

## What a session contains

A restorable conversation is the live state of `PromptCache`, not just the
attention KV:

| Part | Source | Size on the local model |
| --- | --- | --- |
| Token history | `Qwen4Verifier#tokens` | 4 bytes/token |
| Target full-attention KV | `Graph#each_kv` / `transfer_kv` | about 10.9 KB/token (IQ3, 262144 context; 30 chunks) |
| Recurrent/DeltaNet target state + PLE history | `Qwen4Verifier#snapshot` | about 66 MB fixed |
| DFlash2 draft state, including its KV ring and positions | `DraftGraph#snapshot` | about 10 MB fixed |
| Penalty history | rebuilt from the token history by `rewind` | no separate bytes |
| Graph configuration | `PromptCache#configuration_key` | metadata only |
| Session fingerprint / capacity / draft presence | server `@fingerprint` | metadata only |

The in-RAM `PromptCache::Parked` path already performs exactly these
`transfer_kv`, `snapshot` and `rewind` operations. The disk feature reuses them
instead of introducing a second state format for the GPU graph. The snapshots
are the same objects that the RAM cache already trusts across session switches.

Not saved: parked sessions, the internal prefix checkpoints, request RNG state
(the request supplies its seed), and penalty/request options. A restored state
is a single live conversation, saved at its current token count.

## File format

```
magic "CITRON-KV\x01"  (10 bytes)
Marshal.dump(metadata)  (version, fingerprint, capacity, configuration,
                         tokens, target snapshot, draft snapshot, kv_bytes)
KV chunks:
  uint64-le length, then that many raw bytes  (one chunk per KV-layout entry)
```

The metadata is small; the target KV is the large linear part and is streamed
one chunk at a time through `Qwen4Verifier#each_kv`. This avoids materializing
another full copy of a long-context KV on the Ruby heap. Saving writes a
`<name>.tmp.<pid>.<nonce>` file and publishes it with `rename`; vram-mux never
sees a partially written session. Loading reads the KV through a lazy
`Enumerator` that yields chunks to the existing `transfer_kv` upload path and
then restores the target/draft snapshots. Loading also rejects a file when the
model fingerprint, context capacity, draft presence or graph configuration does
not match, and rejects truncated or trailing data.

The metadata currently uses Ruby `Marshal`. Session files must therefore come
from the configured slot-save directory, not from an untrusted upload. A stable,
non-`Marshal` metadata encoding and a checksum are natural hardening follow-ups.

## Server API

`bin/citron` gains `--slot-save-path DIR`.

```
POST /slots/0?action=save
POST /slots/0?action=restore
Content-Type: application/json
{"model": "<model-id>", "filename": "<basename>"}
```

The filename must be a basename; the server joins it to `--slot-save-path`.
Both operations run under the existing single-slot mutex. Responses use the
same fields as llama.cpp/Strata so vram-mux's existing accounting works:

```json
{"n_saved": 15055, "n_written": 250154533, "filename": "..."}
{"n_restored": 15055, "n_read": 250154533, "filename": "..."}
```

`/v1/status` still reports `live_tokens`; save/restore update it. A restore needs
an already loaded graph: the arbiter calls `/v1/load` before restoring. The
server's `/v1/load` builds the graph with its request defaults.

The fork also carries the small lifecycle API needed by vram-mux:
`--model-id`, `GET /v1/status`, `POST /v1/load`, `POST /v1/unload?wait=N`, and
API-only listen mode.

## vram-mux integration

The separate `vram-mux` checkout has a `citron` dialect whose engine now calls
`/slots/0?action=save|restore`; the old `Sessionless` capability was removed.
vram-mux's existing disk cache therefore treats Citron like any other engine:
it indexes sessions by conversation key chain, saves on a yield or idle timer,
restores on a swap, and evicts sessions under its size budget. The local server
wrapper points `--slot-save-path` at the same directory as the arbiter's
session store.

This makes the feature useful beyond a manual API: a conversation can survive
Citron → llama → Citron without re-prefilling the saved prefix.

## Validation

- Ruby tests: `test/disk_cache_test.rb` (round trip and compatibility rejection)
  and the new `/slots/0` server test in `test/server_test.rb`.
- GPU round trip with DFlash2 (262144 context): a 3-token prefill produced a
  76,698,282-byte session; `/v1/unload`, `/v1/load`, restore, and a request with
  the same prompt reported `cache_n=3` and produced the same continuation as a
  fresh baseline run.
- Live vram-mux round trip: saved 15,055 tokens (250,154,533 bytes), restored
  15,055 tokens in 214 ms, and the request recorded
  `action=disk reason=restored`. A 15,037-token first request had `cache_n=0`;
  after the swap the continuation had `cache_n=15055`.
- Store evidence from the live run: vram-mux logged
  `restore route=citron/Qwen4-35B-A3B tokens=15055 mb=238 ms=214` and
  `action=disk reason=restored`.

## Limits and next steps

- **Sampling config is part of the layout.** Citron builds the graph for
  `[batch, candidates, presence_penalty, repetition_penalty]`; a different
  sampling configuration needs a different graph. Restore refuses a mismatch
  instead of reinterpreting bytes; the request then falls back to a normal
  prefill. The first request after restore also drops the restored state if its
  sampling config differs. Decoupling sampling from graph layout (or rebuilding
  the graph with the saved config before applying the current request) is the
  main follow-up for llama.cpp-like flexibility.
- **No fork/prefix checkpoints on disk yet.** Only the final live state is
  written. Restoring a turn-boundary file works through the arbiter's separate
  files; rewinding to an older intermediate checkpoint within one saved file is
  future work. Saving the `PromptCache` checkpoint table would cover it.
- **Fixed state + linear KV.** The target recurrent state and draft state are a
  fixed ~76 MB for this model; the KV grows with context. Files can be several
  GB at 256K context. The writer already streams KV; the snapshots are still
  materialized by `snapshot`, as they are for RAM parking.
- **Trusted storage only.** `Marshal.load` is used for metadata/snapshots. Do
  not expose the slot-save directory to untrusted writers. Replacing this with a
  safe explicit encoder and adding a checksum is a good hardening step.
- **Single slot, serial save/restore.** Save and restore share the serving
  mutex. A save waits for an in-flight turn and a restore cannot overlap
  generation. vram-mux's drain ensures the normal path has no contention.
- **Model/build identity.** The server fingerprint covers model path, context
  size and draft path. The session version/magic guards the producer; adding a
  build/model-format hash would make cross-build compatibility explicit.

## Suggested implementation sequence

The delivered sequence was:

1. Add `each_kv` to `Graph`/`Qwen4Verifier` and `save_session`/`restore_session`
   to `PromptCache`, reusing `snapshot`/`rewind`/`transfer_kv`.
2. Add `--slot-save-path` and the `/slots/0` save/restore handler to the server,
   plus the load/status/model-id lifecycle already required by vram-mux.
3. Add a handler that marks a restored live state for a prefix-based reuse on the
   next request, and validate model/config compatibility before applying it.
4. Implement `Citron.Save`/`Citron.Restore` in vram-mux's `citron` engine and
   remove the sessionless skip; pass the shared session directory to
   `bin/citron`.
5. Test the server round trip first, then the full vram-mux swap path, then save
   checkpoints and hardening as the next iteration.
