# frozen_string_literal: true

module Citron
  # Batched verification parameter table (Phase 2.1 of citron-batched-decode).
  #
  # The single-sequence verify path builds per-token K/V operands with a linear
  # `lane * stride` in Graph#prompt_op, which only expresses W rows of ONE
  # sequence advancing absolute positions. N independent sequences need each row
  # to carry its own K/V region base, its own length word and its own output /
  # sparse-selection operands. This module computes that combined per-row table;
  # it is pure arithmetic so it is unit-testable without a GPU.
  #
  # A row is (sequence s, candidate j) ordered sequence-major. For each row the
  # attention dispatch operands are:
  #   q        query base for this candidate
  #   k,v      K/V region base of the sequence (shader adds cache_position(pos+j))
  #   partial  per-sequence output region
  #   pos      address of the sequence's KV length word
  #   dim, kvheads, repeats, tiles  geometry (shared)
  #   selection per-sequence sparse gather table (0 when dense)
  class BatchedVerify
    # One sequence's addressing inputs.
    Sequence = Struct.new(:kv_base, :kv_stride, :len_word, :q_base, :q_stride,
                          :partial_base, :selection, keyword_init: true)

    attr_reader :rows, :width

    # sequences: Array<Sequence>; width: candidates per sequence (1..8 today).
    def initialize(sequences, width:)
      raise ArgumentError, 'need at least one sequence' if sequences.empty?
      raise ArgumentError, 'width out of range' unless width.between?(1, 8)
      @sequences = sequences
      @width = width
      @rows = build
    end

    # Total dispatch rows = sequences * width.
    def row_count = @rows.size

    # Per-row operands in dispatch order. Each entry mirrors the attention
    # dispatch arg vector [q, k, v, partial, pos, dim, kvheads, repeats, tiles,
    # selection]; geometry fields are filled by the caller from the graph.
    def each_row(&)
      @rows.each(&)
    end

    private

    def build
      rows = []
      @sequences.each_with_index do |s, _si|
        @width.times do |j|
          rows << {
            q: s.q_base + j * s.q_stride,
            k: s.kv_base,
            v: s.kv_base + s.kv_stride,
            partial: s.partial_base + j * s.q_stride,
            pos: s.len_word,
            selection: s.selection,
            sequence: _si,
            candidate: j,
          }
        end
      end
      rows
    end
  end
end