# frozen_string_literal: true

module Citron
  # Batched decode loop (Phase 2.3 of citron-batched-decode).
  #
  # DFlash2.decode drives ONE sequence per round: propose -> verify -> accept ->
  # commit. This orchestrates N sequences together so a round can verify all of
  # them in one batched dispatch (Phase 2.1/2.2) instead of N serialized ones.
  # The orchestration logic is independent of the GPU schedule and is unit-tested
  # with a mock verifier.
  #
  # Each sequence keeps its own anchor, position and acceptance state. A round:
  #   1. proposes `width-1` candidates per sequence (via the block's proposer),
  #   2. hands the N blocks to the verifier's batched verify (one dispatch),
  #   3. accepts per sequence and commits each accepted prefix.
  class BatchedDecode
    Sequence = Struct.new(:anchor, :position, :proposals, :rows, :accepted,
                          :next_id, keyword_init: true)

    # proposer: ->(seq) { Array<token> }  (width-1 candidates)
    # verifier: responds to #batched_verify(blocks) -> Array<Array<row>> and
    #           #batched_commit(seq_index, count).
    def initialize(verifier, proposer:, width:)
      @verifier = verifier
      @proposer = proposer
      @width = width
    end

    # One batched round over `sequences`. Returns the number of rounds run (1)
    # and mutates each sequence's anchor/position/accepted/next_id.
    # `accept` is a caller-supplied predicate ->(proposal_token, row) { true/false }
    # mirroring DFlash2.accept's greedy rejection test; the module does not own
    # the sampling/target machinery.
    def round(sequences, &accept)
      raise ArgumentError, 'acceptance predicate required' unless accept
      blocks = sequences.map do |s|
        s.proposals = @proposer.call(s)
        [s.anchor] + s.proposals
      end
      all_rows = @verifier.batched_verify(blocks, width: @width)
      sequences.each_with_index do |s, i|
        rows = all_rows[i]
        s.rows = rows
        s.accepted = accept_count(s.proposals, rows, &accept)
        s.next_id = correction(s.proposals, rows, s.accepted)
        @verifier.batched_commit(i, 1 + s.accepted)
        s.position += 1 + s.accepted
        s.anchor = s.next_id
      end
      1
    end

    private

    # Greedy acceptance mirroring DFlash2.accept: rows[i] is the target
    # distribution AFTER input i (anchor first), so proposals[i] is checked
    # against rows[i]. Count the leading proposals the predicate keeps.
    def accept_count(proposals, rows, &accept)
      n = 0
      n += 1 while n < proposals.size && accept.call(proposals[n], rows[n])
      n
    end

    def correction(proposals, rows, accepted)
      accepted < proposals.size ? rows[accepted] : rows.last
    end
  end
end