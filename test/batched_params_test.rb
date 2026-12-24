# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/citron/batched_params'
require_relative '../lib/citron/batched_verify'

class BatchedParamsTest < Minitest::Test
  Seq = Citron::BatchedVerify::Sequence
  GEO = { dim: 256, kvheads: 8, repeats: 1, tiles: 16 }

  def test_pack_row_is_sixteen_words_little_endian
    row = { q: 1, k: 2, v: 3, partial: 4, pos: 5, selection: 0 }
    packed = Citron::BatchedParams.pack_row(row, GEO)
    assert_equal 64, packed.bytesize
    words = packed.unpack('L16')
    assert_equal [1, 2, 3, 4, 5, 0], words[0, 6] # addressing words
    assert_equal [256, 8, 1, 16], words[6, 4]    # geometry
    assert_equal [0] * 6, words[10, 6]           # padding
  end

  def test_pack_rows_concatenates
    rows = [{ q: 1, k: 2, v: 3, partial: 4, pos: 5, selection: 0 }] * 2
    assert_equal 128, Citron::BatchedParams.pack_rows(rows, GEO).bytesize
  end

  def test_validate_row_accepts_full_row
    row = { q: 1, k: 2, v: 3, partial: 4, pos: 5, selection: 0 }
    assert_equal row, Citron::BatchedParams.validate_row!(row)
  end

  def test_validate_row_rejects_missing_word
    assert_raises(ArgumentError) { Citron::BatchedParams.validate_row!({ q: 1 }) }
  end

  def test_pack_row_rejects_overflow
    big = { q: 1, k: 2, v: 3, partial: 4, pos: 5, selection: 0 }
    # 6 addressing + 11 geometry = 17 > 16
    assert_raises(ArgumentError) { Citron::BatchedParams.pack_row(big, GEO.merge(a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7)) }
  end

  def test_bridge_from_verify_rows_preserves_bases
    sequences = [
      Seq.new(kv_base: 0, kv_stride: 2, len_word: 10, q_base: 100, q_stride: 4, partial_base: 200, selection: 300),
      Seq.new(kv_base: 500, kv_stride: 2, len_word: 11, q_base: 600, q_stride: 4, partial_base: 700, selection: 800),
    ]
    table = Citron::BatchedVerify.new(sequences, width: 2).rows
    # sequence 0 rows carry kv_base 0; sequence 1 rows carry kv_base 500
    assert_equal 0, table[0][:k]
    assert_equal 500, table[2][:k]
    assert_equal 10, table[0][:pos] # len_word seq0
    assert_equal 11, table[2][:pos] # len_word seq1
    # packed buffer round-trips the k bases (word index 1 of each row).
    # sequence-major: seq0 rows 0-1 (words 0-31), seq1 rows 2-3 (words 32-63).
    packed = Citron::BatchedParams.pack_rows(table, GEO).unpack('L*')
    assert_equal 0, packed[1]    # row 0 (seq0) k
    assert_equal 500, packed[33] # row 2 (seq1) k = word 32+1
  end

  def test_build_dispatches_one_per_template_with_all_rows
    sequences = [
      Seq.new(kv_base: 0, kv_stride: 2, len_word: 10, q_base: 100, q_stride: 4, partial_base: 200, selection: 300),
      Seq.new(kv_base: 500, kv_stride: 2, len_word: 11, q_base: 600, q_stride: 4, partial_base: 700, selection: 800),
    ]
    rows = Citron::BatchedVerify.new(sequences, width: 2).rows
    templates = [[3, [8, 16], false], [7, [128, 1], true]]
    dispatches = Citron::BatchedParams.build_dispatches(templates, [rows, rows], GEO)
    assert_equal 2, dispatches.size
    # each dispatch carries all rows (seq0+seq1)*width = 4
    assert_equal 4, dispatches[0][3]
    assert_equal 4, dispatches[1][3]
    assert_equal 3, dispatches[0][0] # kernel preserved
    assert_equal [8, 16], dispatches[0][2] # groups preserved
    # packed params hold every row: 4 rows * 16 words
    assert_equal 64, dispatches[0][1].unpack('L*').size
  end

  def test_build_dispatches_rejects_malformed_row
    rows = [{ q: 1 }] # missing operand words
    assert_raises(ArgumentError) { Citron::BatchedParams.build_dispatches([[3, [8, 16], false]], [rows], GEO) }
  end

  def test_pack_prompt_row_replaces_lane_stride_with_row_addresses
    # attention dispatch operand order: q,k,v,partial,pos,dim,kvheads,repeat,tiles,selection
    args = [100, 0, 300, 0, 10, 256, 8, 1, 16, 200, 300]
    # row for sequence 0, row 0: kv_base 0, pos len 10, partial 200, selection 300
    row = { q: 100, k: 0, v: 300, partial: 200, pos: 10, selection: 300, dim: 256, kvheads: 8, repeat_heads: 1, tiles: 16 }
    packed = Citron::BatchedParams.pack_prompt_row(args, [0, 1, 2, 4, 9, 10], row).unpack('L*')
    # k (operand 1) replaced with row's kv_base 0; pos (4) -> 10; partial (9) -> 200
    assert_equal 0, packed[1]    # k = row kv_base (was 0 in args, stays 0)
    assert_equal 10, packed[4]   # pos = row len
    assert_equal 200, packed[9]  # partial = row partial_base
    assert_equal 300, packed[10] # selection = row selection
  end

  def test_pack_prompt_row_uses_sequence_one_bases
    args = [100, 0, 300, 0, 10, 256, 8, 1, 16, 200, 300]
    # row for sequence 1: kv_base 500, len 11, partial 700, selection 800
    row = { q: 600, k: 500, v: 900, partial: 700, pos: 11, selection: 800, dim: 256, kvheads: 8, repeat_heads: 1, tiles: 16 }
    packed = Citron::BatchedParams.pack_prompt_row(args, [0, 1, 2, 4, 9, 10], row).unpack('L*')
    assert_equal 500, packed[1]  # k = sequence-1 kv_base
    assert_equal 11, packed[4]   # pos = sequence-1 len
    assert_equal 700, packed[9]  # partial = sequence-1 partial_base
    assert_equal 800, packed[10] # selection = sequence-1 selection
  end
end