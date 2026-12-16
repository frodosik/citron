require_relative 'generation'
require_relative 'session_codec'

module Citron
  # One resident sequence. The token history describes the KV actually written on
  # device, including any accepted draft tokens. Checkpoints only belong to this history.
  class PromptCache
    SPACING = 8192
    MAX_CHECKPOINTS = 32
    SESSION_MAGIC = "CITRON-KV\x02".b
    CHECKPOINT_MAGIC = "CITRON-CKPT\x01".b
    Parked = Struct.new(:key, :tokens, :kv, :target, :draft, :checkpoints, :bytes)
    attr_reader :cached_tokens

    def initialize(model, vocab, capacity, draft: nil, looped: nil, langfix: false, gpu_index: nil, sessions: 4, ram_mib: 8192)
      @looped = Weights.loop_adapter(looped) if looped
      @langfix = langfix
      @session_limit, @budget = sessions, ram_mib*1024**2
      @parked = []
      @checkpoints = {}
      @restored = false
      @model, @vocab, @capacity, @draft, @gpu_index = model, vocab, capacity, draft, gpu_index
    end

    def close
      @parked.clear
      release_graph
    end

    def loaded? = !@target.nil?

    def live_tokens = @target ? @target.tokens.size : 0

    # Allocate the model and verifier graphs without a prompt. The HTTP server
    # exposes this as POST /v1/load, so the arbiter owns loading before a request.
    def load(sampling:)
      return if loaded?
      bind(sampling, nil)
      @key = nil
      @cached_tokens = 0
      @restored = false
    end

    private def release_graph
      @lifetime&.close
      @lifetime = @configuration = @target = @drafter = nil
      @checkpoints = {}
      @restored = false
    end

    # Persist the live conversation. The target KV is written as a stream of
    # length-prefixed chunks; the smaller token/recurrent/draft snapshots are
    # serialized with Marshal. The file is published with rename so the arbiter
    # never indexes a partially written session.
    def save_session(path, fingerprint:)
      raise ArgumentError, 'model is not loaded' unless @target
      tokens = @target.tokens.dup
      raise ArgumentError, 'no live conversation to save' if tokens.empty?
      metadata = {version: 2, fingerprint: fingerprint, capacity: @capacity, configuration: @configuration,
                  tokens: tokens, target: @target.snapshot, draft: @drafter&.snapshot,
                  kv_bytes: @target.kv_bytes(tokens.size)}
      temporary = "#{path}.tmp.#{Process.pid}.#{rand(1 << 32)}"
      begin
        File.open(temporary, 'wb') do |file|
          file.write(SESSION_MAGIC)
          SessionCodec.dump(metadata, file)
          if @target.respond_to?(:each_kv)
            @target.each_kv(tokens.size) do |chunk|
              file.write([chunk.bytesize].pack('Q<'))
              file.write(chunk)
            end
          else
            @target.transfer_kv(tokens.size).each do |chunk|
              file.write([chunk.bytesize].pack('Q<'))
              file.write(chunk)
            end
          end
          file.flush
          file.fsync
        end
        File.rename(temporary, path)
        persist_checkpoints(path, fingerprint)
        [tokens.size, File.size(path)]
      ensure
        File.unlink(temporary) if File.exist?(temporary)
      end
    end

    # Load a saved conversation into the graph the server built with /v1/load.
    # The file is rejected if the model, capacity, draft or graph configuration
    # differs: those layouts cannot be reinterpreted safely.
    def restore_session(path, fingerprint:)
      raise ArgumentError, 'model is not loaded' unless @target
      bytes = File.size(path)
      File.open(path, 'rb') do |file|
        raise ArgumentError, 'not a Citron session file' unless file.read(SESSION_MAGIC.bytesize) == SESSION_MAGIC
        metadata = SessionCodec.load(file)
        raise ArgumentError, 'unsupported session version' unless metadata.is_a?(Hash) && metadata[:version] == 2
        raise ArgumentError, 'session belongs to another model' unless metadata[:fingerprint] == fingerprint
        raise ArgumentError, 'session capacity mismatch' unless metadata[:capacity] == @capacity
        raise ArgumentError, 'session graph configuration mismatch' unless metadata[:configuration] == @configuration
        draft = metadata[:draft]
        raise ArgumentError, 'session draft configuration mismatch' unless draft.nil? == @drafter.nil?
        tokens = metadata[:tokens]
        raise ArgumentError, 'invalid session tokens' unless tokens.is_a?(Array) && tokens.size <= @capacity
        expected = metadata[:kv_bytes]
        total = 0
        chunks = Enumerator.new do |out|
          while (packed = file.read(8))
            raise ArgumentError, 'truncated session KV' unless packed.bytesize == 8
            size = packed.unpack1('Q<')
            chunk = file.read(size)
            raise ArgumentError, 'truncated session KV' unless chunk && chunk.bytesize == size
            total += size
            out << chunk
          end
        end
        @target.transfer_kv(tokens.size, chunks)
        raise ArgumentError, 'session KV length mismatch' unless total == expected
        raise ArgumentError, 'trailing session data' unless file.eof?
        @target.tokens.replace(tokens)
        @target.rewind(tokens.size, metadata[:target])
        @drafter&.rewind(draft)
        @checkpoints = load_checkpoints(path, fingerprint)
        @key = nil
        @cached_tokens = tokens.size
        @restored = true
        [tokens.size, bytes]
      end
    end

    def generate(ids, limit, sampling:, seed:, reuse:, key: nil, timings: nil, &emit)
      sampling = sampling.for_generation(@vocab, ids)
      if @restored
        # A restored graph is only valid for the configuration it was saved
        # with. A different sampling config needs a fresh graph; do not park the
        # incompatible GPU layout.
        release_graph if configuration_key(sampling) != @configuration
        @key = key
        @restored = false
      end
      bind(sampling,ids.size-1)
      boundary = ids.size - 1
      position = select_session(key,ids,boundary,reuse)
      unless position == @target.position
        target_state, draft_state = @checkpoints[position]
        @target.rewind(position,target_state)
        @drafter&.rewind(draft_state)
        @checkpoints.delete_if { |n,_| n > position }
      end
      trim_parked(@session_limit-1, @checkpoints.size*state_bytes)
      @key = key
      @cached_tokens = @target.position
      fresh = ids.size - @cached_tokens - (limit.zero? ? 1 : 0)
      timings&.start_prompt(fresh, @cached_tokens)
      @drafter&.flush_injection
      while @target.position < boundary
        pos = @target.position
        stop = [boundary, (pos / SPACING + 1) * SPACING].min
        if @drafter && stop-pos > 2048
          # Everything before this suffix falls out of the drafter's sliding window.
          @drafter.rewind(nil)
        end
        @target.prefill(ids.slice(pos,stop-pos)) do |first,n|
          next unless @drafter
          offset = [stop-2048-first,0].max
          retained = [n-2048,0].max
          (offset...n).step(32) do |i|
            @drafter.inject(first+i,[32,n-i].min,source_row:i-retained)
          end
        end
        checkpoint(stop)
      end
      if limit.zero?
        timings&.finish_prompt
        return
      end

      rng = Random.new(seed)
      @target.langfix_phase = LangFixPhase.new(@vocab,ids) if @langfix
      row = @target.step(ids.last)
      token = sampling.sample(row,rng)
      timings&.finish_prompt
      if @drafter
        @drafter.inject(boundary,1,defer:true)
        adaptive = DFlash2::AdaptiveWindow.new if sampling.greedy_throughout?
        DFlash2.decode(@target,@drafter,@vocab,token,limit,@capacity,8,sampling,rng,
                       Random.new(seed ^ 0x85ebca6b),0.35,adaptive,&emit)
      else
        limit.times do |i|
          break if Vocab.eog?(@vocab,token)
          yield token
          sampling = sampling.after_token(token)
          token = sampling.sample(@target.step(token),rng) if i+1 < limit
        end
      end
    rescue StandardError
      # A failed dispatch may already have changed part of the device state.
      release_graph
      raise
    end

    private

    def configuration_key(sampling)
      batch = Qwen4.prefill_batch(@capacity, model: @model, capacity: @capacity, verifier: !!@draft, looped: @looped)
      candidates = sampling.greedy_throughout? ? 1 : sampling.top_k
      [batch,candidates,sampling.presence_penalty,sampling.repetition_penalty]
    end

    def bind(sampling,prompt_tokens)
      # Record the long-prompt schedules once; the same graphs accept short tails.
      batch = Qwen4.prefill_batch(@capacity, model: @model, capacity: @capacity, verifier: !!@draft, looped: @looped)
      candidates = sampling.greedy_throughout? ? 1 : sampling.top_k
      key = [batch,candidates,sampling.presence_penalty,sampling.repetition_penalty]
      return if key == @configuration
      park(@session_limit) if @target
      release_graph
      @lifetime = Compute::Lifetime.new
      draft = DraftGraph.new(@draft,8,target:@model) if @draft
      Qwen4Verifier.open(@model,@capacity,gpu_index:@gpu_index,langfix:@langfix,candidates:candidates,sampling:sampling,
                         taps:draft ? draft.taps : [],batch:batch,ordinary:!draft,looped:@looped,device_features:true,
                         lifetime:@lifetime,prompt_tokens:prompt_tokens) do |target|
        @target = target
        draft&.run(buffers:target.draft_buffers,lifetime:@lifetime) { |handle| @drafter = handle }
      end
      @configuration = key
    end

    def reusable(tokens, checkpoints, ids, boundary)
      n = 0
      max = [tokens.size,boundary].min
      n += 1 while n < max && ids[n] == tokens[n]
      return n if n == tokens.size
      checkpoints.keys.select { |pos| pos <= n }.max || 0
    end

    def select_session(key, ids, boundary, reuse)
      live = @target.tokens
      active = reuse && key == @key ? reusable(live,@checkpoints,ids,boundary) : 0
      best = nil
      position = active
      if reuse
        @parked.each do |entry|
          next unless entry.key == key
          n = reusable(entry.tokens,entry.checkpoints,ids,boundary)
          next if key.nil? && n*4 < entry.tokens.size
          best, position = entry, n if n > position
        end
      end
      if best
        @parked.delete_if { |entry| entry.equal?(best) }
        park unless key && key == @key
        @target.transfer_kv(position,best.kv)
        @target.tokens.replace(best.tokens.first(position))
        target_state,draft_state = if position == best.tokens.size
                                     [best.target,best.draft]
                                   else
                                     best.checkpoints.fetch(position)
                                   end
        @target.rewind(position,target_state)
        @drafter&.rewind(draft_state)
        @checkpoints = best.checkpoints.select { |n,_| n <= position }
      elsif !live.empty? && (key != @key || (reuse && !key && active*2 < live.size))
        park
      end
      if !best && key != @key
        # Different explicit identities have independent rollback histories.
        @checkpoints = {}
      end
      position
    end

    def state_bytes = @target.state_bytes + (@drafter&.state_bytes || 0)
    def parked_bytes = @parked.sum(&:bytes)

    def trim_parked(count, reserved_bytes)
      @parked.shift while !@parked.empty? && (@parked.size > count || parked_bytes+reserved_bytes > @budget)
    end

    def park(max_entries = @session_limit-1)
      tokens = @target.tokens
      return if tokens.empty? || max_entries.zero?
      bytes = @target.kv_bytes(tokens.size) + state_bytes + tokens.size*8
      return if bytes > @budget
      @parked.delete_if { |entry| entry.key == @key } if @key
      points = @checkpoints.dup
      points.shift until points.empty? || bytes + points.size*state_bytes <= @budget
      bytes += points.size*state_bytes
      trim_parked(max_entries-1, bytes)
      @parked << Parked.new(@key,tokens.dup,@target.transfer_kv(tokens.size),@target.snapshot,
                            @drafter&.snapshot,points,bytes)
    end

    def checkpoint(position)
      @checkpoints.delete_if { |n,_| n % SPACING != 0 }
      bytes = state_bytes
      return if bytes > @budget
      @checkpoints.shift while !@checkpoints.empty? &&
        (@checkpoints.size >= MAX_CHECKPOINTS || (@checkpoints.size+1)*bytes + parked_bytes > @budget)
      trim_parked(@session_limit-1, (@checkpoints.size+1)*bytes)
      @checkpoints[position] = [@target.snapshot,@drafter&.snapshot]
    end

    # Checkpoint files live beside the session file, one per turn-boundary
    # position, so vram-mux can score and evict them model-agnostically.
    def persist_checkpoints(path, fingerprint)
      Dir.glob("#{path}.ckpt.*").each { |stale| File.unlink(stale) }
      stamp = Time.now.to_i
      @checkpoints.each do |position, states|
        target_state, draft_state = states
        checkpoint_path = "#{path}.ckpt.#{position}"
        temporary = "#{checkpoint_path}.tmp.#{Process.pid}.#{rand(1 << 32)}"
        begin
          File.open(temporary, 'wb') do |file|
            file.write(CHECKPOINT_MAGIC)
            SessionCodec.dump({version: 1, position: position, timestamp: stamp,
                               key: @key, fingerprint: fingerprint}, file)
            SessionCodec.dump(target_state, file)
            SessionCodec.dump(draft_state, file)
            file.flush
            file.fsync
          end
          File.rename(temporary, checkpoint_path)
        ensure
          File.unlink(temporary) if File.exist?(temporary)
        end
      end
    end

    def load_checkpoints(path, fingerprint)
      checkpoints = {}
      Dir.glob("#{path}.ckpt.*").sort.each do |checkpoint_path|
        next unless File.file?(checkpoint_path)
        File.open(checkpoint_path, 'rb') do |file|
          unless file.read(CHECKPOINT_MAGIC.bytesize) == CHECKPOINT_MAGIC
            raise ArgumentError, 'not a Citron checkpoint file'
          end
          metadata = SessionCodec.load(file)
          unless metadata.is_a?(Hash) && metadata[:version] == 1
            raise ArgumentError, 'unsupported checkpoint version'
          end
          unless metadata[:fingerprint] == fingerprint
            raise ArgumentError, 'checkpoint belongs to another model'
          end
          position = metadata[:position]
          checkpoints[position] = [SessionCodec.load(file), SessionCodec.load(file)]
        end
      end
      checkpoints
    end
  end
end
