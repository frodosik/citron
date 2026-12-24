# frozen_string_literal: true

require_relative 'batched_verify'

module Citron
  # Per-layer row tables for a batched verify round (task 2.1 dispatch core).
  #
  # Attention is per-layer: each layer reserves its own KV region
  # (Graph#write_attention_cache, one @kv_layout entry per layer). A batched
  # dispatch therefore carries, per layer, that layer's KV bases — a single
  # shared row table cannot express the layer dimension. This module builds one
  # BatchedVerify row table per layer so BatchedParams.build_dispatches can take
  # rows_per_template. Pure arithmetic; host-testable without a GPU.
  module BatchedLayers
    # layer_kv_bases: Array indexed by layer; each entry is an Array of KV region
    #   bases, one per sequence (length == seqs.size).
    # seqs: Array of BatchedVerify::Sequence carrying the shared per-sequence
    #   addressing (q_base, q_stride, partial_base, len_word, selection). Their
    #   kv_base/kv_stride are ignored here; the layer's base is substituted.
    # width: candidates per sequence (1..8).
    # Returns Array indexed by layer, each an Array of row hashes for that
    # layer's dispatch (sequence-major, BatchedParams-compatible).
    def self.rows_per_template(layer_kv_bases, seqs, width:)
      raise ArgumentError, 'one KV base per sequence per layer' if layer_kv_bases.any? { |bases| bases.size != seqs.size }
      layer_kv_bases.map do |bases|
        layered = seqs.each_with_index.map do |s, i|
          BatchedVerify::Sequence.new(kv_base: bases[i], kv_stride: s.kv_stride,
                                     len_word: s.len_word, q_base: s.q_base,
                                     q_stride: s.q_stride, partial_base: s.partial_base,
                                     selection: s.selection)
        end
        BatchedVerify.new(layered, width: width).rows
      end
    end
  end
end