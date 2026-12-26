# Findings: citron-parallel-slots spec review

Change: `citron-parallel-slots` · Issue: `frodosik/citron#1` · Worktree branch: `1-citron-parallel-slots`

## Verdict: approve (fresh re-review, 2026-12-24)

All acceptance criteria mapped (spec.md:5-45 ↔ tasks.md:7-32); q1-q6 consistent with
`docs/citron-parallel-slots-design.md:52-62`; budget notation unified to 262144 (matches
`docs/disk-kv-cache.md:30`); Verify commands real (`ruby test/<file>_test.rb`; suite `rake test`
needs `rake native`, Rakefile:76); source refs verified (server.rb:127, qwen4_verifier.rb:410,
prompt_cache.rb:264); no scope creep.

## Folded findings (first review pass)

1. **blocker → resolved** — design-doc not resolvable in worktree. Fixed: copied
   `docs/citron-parallel-slots-design.md` + `citron-q6-1.svg` into worktree `docs/` (untracked).
   Reviewer suggested commit; **owner directive supersedes**: temporary file, delete after
   implementation, do NOT commit. Resolvability satisfied by the untracked copy.
2. **nit → folded** — budget notation inconsistent (256k / 262k / 262144). Unified to 262144 in
   proposal.md:12, design.md:20, spec.md:7.
3. **nit → folded** — bench requirement missing from spec delta. Added
   `Requirement: bench N=2 vs N=1 documented` (spec.md:38-45).
4. **nit → folded** — tasks.md task 4 named no test file. Now `ruby test/slot_e2e_test.rb`
   (timing-log-per-slot assertion), tasks.md:26.

## Gate status

- OpenSpec artifacts: proposal.md, design.md, tasks.md, specs/parallel-slots/spec.md — present (untracked).
- Fresh spec-review verdict: **approve**.
- Owner G1: **pending** → set `stage:approved` on issue #1, then coder may implement.

## GPU verification (2026-12-24, worktree engine on :8099, RX 7900 XTX)

Engine restarted from the worktree branch (owner-run script); `/props` → `total_slots: 2`,
`/slots` → two 131072-token regions; host suite still green after the restart.

Concurrency sweep (192-token generations, unique `prompt_cache_key` per stream, warmup
excluded, clean rerun after one arbiter idle-eviction outlier at n=4):

| streams | aggregate tok/s | per-stream tok/s | wall (last stream) |
|---------|----------------|------------------|--------------------|
| 1       | 436            | 621              | 0.44 s             |
| 2       | 340            | ~612             | 1.13 s             |
| 3       | 334            | ~617             | 1.72 s             |
| 4       | 460–486        | ~625             | 1.58–1.67 s        |
| 5       | 463            | ~619             | 2.07 s             |
| 6       | 482            | ~622             | 2.39 s             |

VRAM flat at 18.39 GiB across every level (≤ 25.75 GiB budget). Slot-switch log fires on
real traffic: 11–40 ms for 118-token contexts; a 156k-token key=nil churn saved in 966 ms.

**Verdict:** aggregate throughput is GPU-bound (~450–490 tok/s) and does NOT scale with
slot count — per-request wall time grows ~linearly with concurrency while per-stream decode
speed stays ~620 tok/s. 3–4 slots buy zero throughput; they only reduce park/restore churn
for >2 concurrent conversations (each large-context switch can cost ~1 s). Throughput gains
require the blocked graph-level batched forward (tasks 2.1/2.2), not more slots.