# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/citron/batched_cursors'

class BatchedCursorsTest < Minitest::Test
  def test_starts_at_zero_for_every_sequence
    cursors = Citron::BatchedCursors.new([900, 950, 1000])
    assert_equal [0, 0, 0], cursors.lengths
    assert_equal [900, 950, 1000], cursors.len_words
  end

  def test_advance_moves_only_that_sequence
    cursors = Citron::BatchedCursors.new([900, 950])
    cursors.advance(0, 5)
    assert_equal 5, cursors.position(0)
    assert_equal 0, cursors.position(1)
    assert_equal [5, 0], cursors.lengths
  end

  def test_advance_accumulates
    cursors = Citron::BatchedCursors.new([900])
    cursors.advance(0, 3)
    cursors.advance(0, 4)
    assert_equal 7, cursors.position(0)
  end

  def test_rejects_empty_sequence_list
    assert_raises(ArgumentError) { Citron::BatchedCursors.new([]) }
  end

  def test_rejects_out_of_range_index
    cursors = Citron::BatchedCursors.new([900])
    assert_raises(RangeError) { cursors.advance(1, 1) }
  end

  def test_rejects_negative_commit
    cursors = Citron::BatchedCursors.new([900])
    assert_raises(RangeError) { cursors.advance(0, -1) }
  end
end