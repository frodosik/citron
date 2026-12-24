# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/citron/batched_verify'
require_relative '../lib/citron/batched_params'

# Integration: the BatchedVerify per-row table is the addressing source for
# BatchedParams. These tests prove the Verify -> Params handoff carries each
# sequence's own KV base / length word into the packed dispatch buffer, and
# that pack_prompt_row consumes a verify row correctly. Host-level, no GPU.
class BatchedPipelineTest < Minitest::Test
  Seq = Citron::BatchedVerify::Sequence

  def seq(kv_base:, len:)
    Seq.new(kv_base: kv_base, kv_stride: 64, len_word: 900 + len,
            q_base: 5000, q_stride: 32, partial_base: 7000, selection: 0)
  end

  # Two sequences (kv_base 100 len 10, kv_base 200 len 20), width 2 -> 4 rows,
  # sequence-major. Row k bases: 100,100,200,200. Row pos: 910,910,920,920.
  def rows
    Citron::BatchedVerify.new([seq(kv_base: 100, len: 10), seq(kv_base: 200, len: 20)], width: 2).rows
  end

  def test_build_dispatches_carries_per_sequence_addresses
    geometry = { dim: 256, kvheads: 8, repeats: 1, tiles: 16 }
    dispatches = Citron::BatchedParams.build_dispatches([[3, [8, 16], false]], [rows], geometry)

    assert_equal 1, dispatches.size
    kernel, packed, groups, n_rows, independent = dispatches[0]
    assert_equal 3, kernel
    assert_equal [8, 16], groups
    assert_equal 4, n_rows
    assert_equal false, independent

    words = packed.unpack('L*')
    assert_equal 64, words.size # 4 rows x 16 words

    # Per-sequence K base lands at operand word index 1 of each row.
    assert_equal 100, words[1]  # row0 (seq a) k
    assert_equal 100, words[17] # row1 (seq a) k
    assert_equal 200, words[33] # row2 (seq b) k
    assert_equal 200, words[49] # row3 (seq b) k

    # Per-sequence length word at operand word index 4 of each row.
    assert_equal 910, words[4]  # row0 pos
    assert_equal 910, words[20] # row1 pos
    assert_equal 920, words[36] # row2 pos
    assert_equal 920, words[52] # row3 pos
  end

  def test_pack_prompt_row_consumes_verify_row
    row = rows[2] # seq b, candidate 0: q=5000 k=200 v=264 partial=7000 pos=920
    args = [11, 22, 33, 44, 55, 66, 77, 88, 99, 100, 110] # placeholder arg vector
    fields = [0, 1, 2, 9, 4, 10] # operand indices -> q,k,v,partial,pos,selection

    packed = Citron::BatchedParams.pack_prompt_row(args, fields, row)
    words = packed.unpack('L*')
    assert_equal 16, words.size

    assert_equal 5000, words[0]  # q
    assert_equal 200, words[1]   # k (per-sequence base, replaces lane*stride)
    assert_equal 264, words[2]   # v
    assert_equal 920, words[4]   # pos (per-sequence length word)
    assert_equal 7000, words[9]  # partial
    assert_equal 0, words[10]    # selection
    # Untouched operand slots keep their placeholder values (indices 3,5,6,7,8).
    assert_equal 44, words[3]
    assert_equal 66, words[5]
    assert_equal 77, words[6]
    assert_equal 88, words[7]
    assert_equal 99, words[8]
  end
end