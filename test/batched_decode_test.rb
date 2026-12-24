# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/citron/batched_decode'

class BatchedDecodeTest < Minitest::Test
  # Mock verifier: returns one row per block, records commits. rows[i] is the
  # target distribution AFTER input i (anchor first), so rows[i] <-> proposals[i].
  class MockVerifier
    attr_reader :commits, :last_blocks
    def initialize(rows_per_block = nil)
      @rows_per_block = rows_per_block
      @commits = []
    end
    def batched_verify(blocks, width:)
      @last_blocks = blocks
      blocks.map { |block| @rows_per_block ? @rows_per_block.call(block) : block.dup }
    end
    def batched_commit(i, count) = @commits << [i, count]
  end

  Seq = Citron::BatchedDecode::Sequence
  GREEDY = ->(token, row) { token == row }

  def test_round_proposes_and_commits_each_sequence
    # rows mirror the proposals -> every proposal matches -> accepted = size
    v = MockVerifier.new(->(_block) { [101, 102, 103] })
    d = Citron::BatchedDecode.new(v, proposer: ->(s) { [101, 102, 103] }, width: 4)
    seqs = [Seq.new(anchor: 1, position: 5, proposals: nil, rows: nil, accepted: nil, next_id: nil),
            Seq.new(anchor: 2, position: 7, proposals: nil, rows: nil, accepted: nil, next_id: nil)]
    d.round(seqs, &GREEDY)
    assert_equal [1, 101, 102, 103], v.last_blocks[0]
    assert_equal [[0, 4], [1, 4]], v.commits # 1 + 3 accepted
    assert_equal 5 + 4, seqs[0].position
    assert_equal 7 + 4, seqs[1].position
  end

  def test_all_accepted_uses_bonus_from_last_row
    # rows == proposals -> all accepted; bonus = rows.last = 103
    v = MockVerifier.new(->(_block) { [101, 102, 103] })
    d = Citron::BatchedDecode.new(v, proposer: ->(s) { [101, 102, 103] }, width: 4)
    seqs = [Seq.new(anchor: 1, position: 0, proposals: nil, rows: nil, accepted: nil, next_id: nil)]
    d.round(seqs, &GREEDY)
    assert_equal 3, seqs[0].accepted
    assert_equal 103, seqs[0].next_id # rows.last (bonus)
    assert_equal 103, seqs[0].anchor
  end

  def test_partial_accept_stops_at_first_rejection
    # rows[0]=101 matches proposals[0]=101; rows[1]=999 != 102 -> reject at 1
    v = MockVerifier.new(->(_block) { [101, 999, 888] })
    d = Citron::BatchedDecode.new(v, proposer: ->(s) { [101, 102, 103] }, width: 4)
    seqs = [Seq.new(anchor: 1, position: 0, proposals: nil, rows: nil, accepted: nil, next_id: nil)]
    d.round(seqs, &GREEDY)
    assert_equal 1, seqs[0].accepted
    assert_equal 999, seqs[0].next_id # correction = rows[accepted]
    assert_equal [0, 2], v.commits[0] # 1 + 1
  end

  def test_requires_acceptance_predicate
    v = MockVerifier.new
    d = Citron::BatchedDecode.new(v, proposer: ->(s) { [1] }, width: 2)
    assert_raises(ArgumentError) do
      d.round([Seq.new(anchor: 1, position: 0, proposals: nil, rows: nil, accepted: nil, next_id: nil)])
    end
  end

  def test_width_is_passed_to_verifier
    captured = nil
    v = MockVerifier.new
    v.define_singleton_method(:batched_verify) { |blocks, width:| captured = width; blocks.map(&:dup) }
    d = Citron::BatchedDecode.new(v, proposer: ->(s) { [1] }, width: 6)
    d.round([Seq.new(anchor: 1, position: 0, proposals: nil, rows: nil, accepted: nil, next_id: nil)]) { |t, row| t == row }
    assert_equal 6, captured
  end
end