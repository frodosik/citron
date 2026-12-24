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
    # templates: Array<[kernel, groups, independent]> — one per dispatch.
    # rows_per_template: Array indexed by template; each entry is THAT dispatch's
    #   per-row table (per-(sequence, candidate) addressing). Each dispatch carries
    #   its own rows, so per-layer/per-dispatch KV bases are preserved — a single
    #   shared row table cannot express per-layer KV (findings, task 2.1 gap).
    # geometry: shared geometry words (dim, kvheads, repeats, tiles).
    # Returns one dispatch per template: [kernel, packed_params, groups, n_rows,
    # independent], where packed_params concatenates that template's rows.
    def self.build_dispatches(templates, rows_per_template, geometry)
      templates.each_with_index.map do |(kernel, groups, independent), i|
        rows = rows_per_template.fetch(i)
        rows.each { |row| validate_row!(row) }
        [kernel, pack_rows(rows, geometry), groups, rows.size, independent]
      end
    end

    # Map a prompt-op operand word index to the BatchedVerify row key. The
    # attention dispatch orders operands q,k,v,partial,pos,dim,kvheads,
    # repeat_heads,tiles,selection; operand fields are indices into args.
    FIELD_KEYS = { 0 => :q, 1 => :k, 2 => :v, 9 => :partial, 4 => :pos,
                   5 => :dim, 6 => :kvheads, 7 => :repeat_heads, 8 => :tiles,
                   10 => :selection }.freeze

    # Pack one prompt row's 'L16' buffer, replacing the linear lane*stride step
    # with the row's own per-sequence addresses (Phase 2.1 surgery: prompt_op
    # `params[i] += lane * stride` becomes `params[i] = row[key]`). fields are
    # the operand word indices this kernel reads; geometry fills the rest.
    def self.pack_prompt_row(args, fields, row, geometry = {})
      params = args.dup
      fields.each do |i|
        key = FIELD_KEYS[i]
        params[i] = row.fetch(key) if key
      end
      geometry.each { |key, value| params[FIELD_KEYS.invert[key]] = value if FIELD_KEYS.invert.key?(key) }
      params = params + [0] * (16 - params.size) if params.size < 16
      params.pack('L16')
    end
  end
end