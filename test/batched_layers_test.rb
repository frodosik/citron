# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/citron/batched_layers'

class BatchedLayersTest < Minitest::Test
  Seq = Citron::BatchedVerify::Sequence

  def seq(q_base:, len_word:)
    Seq.new(kv_base: 0, kv_stride: 64, len_word: len_word, q_base: q_base,
            q_stride: 32, partial_base: 7000, selection: 0)
  end

  # Two layers, two sequences, width 2. Layer 0 KV bases 100/200, layer 1 300/400.
  def seqs
    [seq(q_base: 5000, len_word: 910), seq(q_base: 6000, len_word: 920)]
  end

  def test_one_row_table_per_layer
    tables = Citron::BatchedLayers.rows_per_template([[100, 200], [300, 400]], seqs, width: 2)
    assert_equal 2, tables.size
    assert_equal 4, tables[0].size # 2 seqs * width 2
    assert_equal 4, tables[1].size
  end

  def test_each_layer_carries_its_own_kv_base
    tables = Citron::BatchedLayers.rows_per_template([[100, 200], [300, 400]], seqs, width: 2)
    # sequence-major: row0/row1 = seq0, row2/row3 = seq1
    assert_equal 100, tables[0][0][:k] # layer 0, seq 0
    assert_equal 200, tables[0][2][:k] # layer 0, seq 1
    assert_equal 300, tables[1][0][:k] # layer 1, seq 0
    assert_equal 400, tables[1][2][:k] # layer 1, seq 1
  end

  def test_v_base_follows_kv_stride
    tables = Citron::BatchedLayers.rows_per_template([[100]], [seq(q_base: 5000, len_word: 910)], width: 1)
    assert_equal 100, tables[0][0][:k]
    assert_equal 164, tables[0][0][:v] # kv_base + kv_stride (64)
  end

  def test_per_row_positions_and_queries
    tables = Citron::BatchedLayers.rows_per_template([[100]], [seq(q_base: 5000, len_word: 910)], width: 3)
    assert_equal 910, tables[0][0][:pos]
    assert_equal 910, tables[0][2][:pos] # pos is the sequence length word (shader adds candidate offset)
    assert_equal 5000, tables[0][0][:q]
    assert_equal 5064, tables[0][2][:q] # q_base + 2*q_stride
  end

  def test_rejects_mismatched_layer_base_count
    assert_raises(ArgumentError) { Citron::BatchedLayers.rows_per_template([[100]], seqs, width: 2) }
  end
end