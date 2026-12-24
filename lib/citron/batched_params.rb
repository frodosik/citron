# frozen_string_literal: true

module Citron
  # Bridge from a BatchedVerify per-row addressing table to the graph's packed
  # prompt-parameter buffer (Phase 2.1 surgery bridge).
  #
  # prompt_op packs each row as 16 uint32 words ('L16') and advances operand
  # addresses by `lane * stride`. A batched dispatch instead takes each row's
  # operand addresses verbatim from BatchedVerify's per-row hash
  # {q, k, v, partial, pos, selection}, so the linear lane*stride step is
  # replaced by the row's own addresses. Geometry words (dim, kvheads, repeats,
  # tiles) are filled by the caller from the graph. Host-tested; no GPU.
  module BatchedParams
    # Operand words a batched row contributes, in attention-dispatch order.
    OPERAND_WORDS = %i[q k v partial pos selection].freeze

    # Pack one row's addressing words into the 16-word 'L16' buffer the graph
    # appends. `geometry` is a Hash of the shared geometry words (dim, kvheads,
    # repeats, tiles) placed after the addressing words.
    def self.pack_row(row, geometry = {})
      words = OPERAND_WORDS.map { |key| row.fetch(key) }
      words += geometry.values
      words += [0] * (16 - words.size)
      raise ArgumentError, "row overflows 16 words" if words.size > 16
      words.pack('L16')
    end

    # Pack a whole table of rows into one buffer (concatenated 'L16' rows).
    def self.pack_rows(rows, geometry = {})
      rows.map { |row| pack_row(row, geometry) }.join
    end

    # Verify the addressing contract: a row must carry every operand word.
    def self.validate_row!(row)
      missing = OPERAND_WORDS.reject { |key| row.key?(key) }
      raise ArgumentError, "row missing operand words: #{missing.join(',')}" unless missing.empty?
      row
    end

    # Build the combined batched dispatch list (Phase 2.1 surgery core).
    # templates: Array<[kernel, groups, independent]> shared across sequences.
    # rows: BatchedVerify per-row hash table (sequence-major).
    # geometry: shared geometry words (dim, kvheads, repeats, tiles).
    # Returns one dispatch per template: [kernel, packed_params, groups, n_rows,
    # independent], where packed_params concatenates every row's 'L16' buffer.
    def self.build_dispatches(templates, rows, geometry)
      rows.each { |row| validate_row!(row) }
      packed = pack_rows(rows, geometry)
      templates.map do |kernel, groups, independent|
        [kernel, packed, groups, rows.size, independent]
      end
    end
  end
end