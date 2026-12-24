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