# frozen_string_literal: true

module Citron
  # Per-sequence cursors for a batched verification round (task 2.3).
  #
  # The verifier is single-context: verify/commit keep one @position/@pending.
  # A batched round over N sequences needs each sequence's own KV cursor so a
  # commit advances only that sequence (spec: "each sequence commits its own
  # accepted prefix"). This is pure arithmetic so it is unit-testable without a
  # GPU; it does not touch the graph. Recurrent-state-per-sequence is separate.
  class BatchedCursors
    # One sequence's cursor: its KV position and the address of its KV length
    # word (the operand `pos` BatchedVerify writes into each row).
    Sequence = Struct.new(:position, :len_word, keyword_init: true)

    attr_reader :sequences

    # len_words: Array of KV length-word addresses, one per sequence. All
    # sequences start at position 0 (fresh regions) unless seeded.
    def initialize(len_words)
      raise ArgumentError, 'need at least one sequence' if len_words.empty?
      @sequences = len_words.map { |word| Sequence.new(position: 0, len_word: word) }
    end

    # Position cursor of sequence i.
    def position(i) = @sequences.fetch(i).position

    # KV length values to write before a batched dispatch: one per sequence,
    # equal to its current position (the shader derives candidate positions
    # from the length word, BatchedVerify row comment).
    def lengths = @sequences.map(&:position)

    # Length-word addresses, in sequence order (operand `pos` per sequence).
    def len_words = @sequences.map(&:len_word)

    # Advance sequence i by `count` accepted tokens after its commit. Only that
    # sequence moves; the others keep their cursors.
    def advance(i, count)
      raise RangeError, 'sequence index out of range' unless @sequences.fetch(i, nil)
      raise RangeError, 'negative commit' if count.negative?
      @sequences[i].position += count
    end
  end
end