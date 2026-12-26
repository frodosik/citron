# parallel-slots (delta)

## ADDED Requirements

### Requirement: N=2 decode slots with per-slot KV
The engine SHALL run N=2 decode slots, each with an independent KV region capped at 128k tokens
and a per-slot position cursor. Total KV SHALL equal the current single-slot budget (2×128k = 262144).

#### Scenario: two concurrent streams
- **WHEN** two requests are admitted to the resident route
- **THEN** each decodes in its own slot with its own KV region and position cursor
- **AND** total VRAM stays within the 25.75 GiB budget

### Requirement: batched decode pass
The engine SHALL decode N sequences in one batched forward pass (continuous batching), removing
the single-stream mutex serialization.

#### Scenario: batched forward
- **WHEN** N=2 slots are active
- **THEN** one forward pass advances both sequences
- **AND** single-slot routes show no throughput regression

### Requirement: DFlash2 width 8 per sequence
The engine SHALL verify DFlash2 width-8 drafts per sequence inside the batched pass (N×8
candidates), as the default draft.

#### Scenario: speculative draft in batch
- **WHEN** a batched pass runs with N=2
- **THEN** each sequence's width-8 draft is verified in the same pass

### Requirement: per-slot save/restore timing logged
The engine SHALL measure and log per-slot save/restore timing at slot switch.

#### Scenario: slot switch
- **WHEN** a slot is switched out
- **THEN** its save/restore timing is logged (persist itself is out of scope)

### Requirement: bench N=2 vs N=1 documented
The engine SHALL document bench N=2 vs N=1 throughput (tok/s) and VRAM within 25.75 GiB, with no
regression on single-slot routes.

#### Scenario: benchmark
- **WHEN** the N=2 batched build is benched against the N=1 reference
- **THEN** tok/s is documented against `strata-bench parallel2-slot.log`
- **AND** VRAM stays ≤ 25.75 GiB and single-slot routes show no regression