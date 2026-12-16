require 'minitest/autorun'
require 'tmpdir'
require_relative '../lib/citron/prompt_cache'

class DiskCacheTest < Minitest::Test
  # A host-only stand-in for Qwen4Verifier. The real target exposes the same
  # snapshot/rewind/transfer_kv contract; here the KV chunks are tiny strings so
  # the disk format can be tested without a GPU.
  class Target
    attr_reader :tokens

    def initialize
      @tokens = []
      @kv = []
    end

    def position = @tokens.size
    def state_bytes = 8
    def kv_bytes(n) = 2*n
    def snapshot = "state@#{position}"

    def rewind(position, snapshot)
      raise "wrong snapshot #{snapshot.inspect} for #{position}" unless snapshot == "state@#{position}"
      @tokens.slice!(position..)
    end

    def prefill(ids)
      n = position
      @tokens.concat(ids)
      yield n, ids.size
    end

    def transfer_kv(n, data=nil)
      @kv = data ? data.first(n) : Array.new(n) { 'kv' }
    end
  end

  def setup
    @sampling = Citron::Sampling.new
    @open = ->(*, **, &ready) { ready.call(Target.new) }
  end

  def with_cache(ram_mib: 8192)
    cache = Citron::PromptCache.new(nil, nil, 32768, sessions: 4, ram_mib: ram_mib)
    Citron::Qwen4Verifier.stub(:open, @open) { yield cache }
  ensure
    cache&.close
  end

  def test_session_round_trip
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'slot.session')
      with_cache do |cache|
        cache.generate([1, 2, 3, 4], 0, sampling: @sampling, seed: 1, reuse: true)
        tokens, bytes = cache.save_session(path, fingerprint: 'model-fp')
        assert_equal 3, tokens
        assert_equal File.size(path), bytes
      end
      with_cache do |cache|
        cache.load(sampling: @sampling)
        restored, bytes = cache.restore_session(path, fingerprint: 'model-fp')
        assert_equal [3, File.size(path)], [restored, bytes]
        assert_equal 3, cache.live_tokens
        assert_equal 3, cache.cached_tokens
        # continuing a chain that extends the restored tokens reuses the live state
        cache.generate([1, 2, 3, 4], 0, sampling: @sampling, seed: 1, reuse: true)
        assert_equal 3, cache.cached_tokens
      end
    end
  end

  def test_checkpoint_table_round_trips_to_disk
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'slot.session')
      with_cache do |cache|
        cache.generate([1, 2, 3, 4], 0, sampling: @sampling, seed: 1, reuse: true)
        cache.save_session(path, fingerprint: 'model-fp')
        assert File.exist?("#{path}.ckpt.3"), 'expected a turn-boundary checkpoint beside the session'
      end
      with_cache do |cache|
        cache.load(sampling: @sampling)
        cache.restore_session(path, fingerprint: 'model-fp')
        checkpoints = cache.instance_variable_get(:@checkpoints)
        assert_equal({3 => ['state@3', nil]}, checkpoints)
      end
    end
  end

  def test_restore_rejects_a_different_model_or_graph_configuration
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'slot.session')
      with_cache do |cache|
        cache.generate([1, 2, 3, 4], 0, sampling: @sampling, seed: 1, reuse: true)
        cache.save_session(path, fingerprint: 'model-fp')
      end
      with_cache do |cache|
        cache.load(sampling: Citron::Sampling.new(temperature: 0))
        error = assert_raises(ArgumentError) { cache.restore_session(path, fingerprint: 'model-fp') }
        assert_match(/configuration mismatch/, error.message)
      end
      with_cache do |cache|
        cache.load(sampling: @sampling)
        error = assert_raises(ArgumentError) { cache.restore_session(path, fingerprint: 'other-model') }
        assert_match(/another model/, error.message)
      end
    end
  end
end
