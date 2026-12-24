# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/citron/batched_verify'

class BatchedVerifyTest < Minitest::Test
  Seq = Citron::BatchedVerify::Sequence

  def seq(kv_base:, len:)
    Seq.new(kv_base: kv_base, kv_stride: 64, len_word: 900 + len,
            q_base: 5000, q_stride: 32, partial_base: 7000, selection: 0)
  end

  def test_row_count_is_sequences_times_width
    bv = Citron::BatchedVerify.new([seq(kv_base: 100, len: 10), seq(kv_base: 200, len: 20)], width: 4)
    assert_equal 8, bv.row_count
    assert_equal 8, bv.rows.size
  end

  def test_rows_are_sequence_major
    bv = Citron::BatchedVerify.new([seq(kv_base: 100, len: 10), seq(kv_base: 200, len: 20)], width: 3)
    order = bv.rows.map { |r| [r[:sequence], r[:candidate]] }
    assert_equal [[0, 0], [0, 1], [0, 2], [1, 0], [1, 1], [1, 2]], order
  end

  def test_each_sequence_gets_its_own_kv_base
    a = seq(kv_base: 100, len: 10)
    b = seq(kv_base: 200, len: 20)
    bv = Citron::BatchedVerify.new([a, b], width: 2)
    assert_equal 100, bv.rows[0][:k]
    assert_equal 100, bv.rows[1][:k]
    assert_equal 200, bv.rows[2][:k]
    assert_equal 200, bv.rows[3][:k]
    # V base is K base + one token stride.
    assert_equal 164, bv.rows[0][:v]
    assert_equal 264, bv.rows[2][:v]
  end

  def test_position_word_is_per_sequence_length
    a = seq(kv_base: 100, len: 10)
    b = seq(kv_base: 200, len: 20)
    bv = Citron::BatchedVerify.new([a, b], width: 2)
    assert_equal 910, bv.rows[0][:pos]
    assert_equal 910, bv.rows[1][:pos]
    assert_equal 920, bv.rows[2][:pos]
    assert_equal 920, bv.rows[3][:pos]
  end

  def test_candidate_advances_q_and_partial
    bv = Citron::BatchedVerify.new([seq(kv_base: 100, len: 10)], width: 3)
    assert_equal 5000, bv.rows[0][:q]
    assert_equal 5032, bv.rows[1][:q]
    assert_equal 5064, bv.rows[2][:q]
    assert_equal 7000, bv.rows[0][:partial]
    assert_equal 7032, bv.rows[1][:partial]
  end

  def test_width_bounds
    assert_raises(ArgumentError) { Citron::BatchedVerify.new([seq(kv_base: 1, len: 1)], width: 0) }
    assert_raises(ArgumentError) { Citron::BatchedVerify.new([seq(kv_base: 1, len: 1)], width: 9) }
    assert_raises(ArgumentError) { Citron::BatchedVerify.new([], width: 4) }
  end

  def test_empty_sequences_rejected
    assert_raises(ArgumentError) { Citron::BatchedVerify.new([], width: 4) }
  end
end