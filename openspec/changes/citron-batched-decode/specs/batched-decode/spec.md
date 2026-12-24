# Spec delta: batched-decode

## ADDED Requirements

### Requirement: batched verification over N sequences

The engine SHALL run one target forward covering the verification rows of up to N
active sequences, with per-row KV base addressing into per-slot KV regions and
per-row positions. SHALL be gated by a Phase-1 measurement showing the utilization
hypothesis holds.

#### Scenario: two sequences verify in one pass

- **WHEN** two sequences hold slots and both have pending proposals
- **THEN** one forward covers both rows groups, each sequence commits its own
  accepted prefix, and per-stream output matches the unbatched reference

### Requirement: single-stream parity

Batched decode SHALL NOT change single-sequence behaviour: per-stream decode speed
within 5% of the 620 tok/s reference, KV disk layout unchanged (position-indexed
per-slot regions), host suite green.

#### Scenario: one conversation, batched code active

- **WHEN** a single conversation decodes with the batched path compiled in
- **THEN** output tokens and tok/s match the pre-change reference within 5%

### Requirement: bench documented

N=2 vs N=1 aggregate tok/s SHALL be measured with the 2026-12-24 sweep harness and
recorded in findings.md, with VRAM ≤ 25.75 GiB.