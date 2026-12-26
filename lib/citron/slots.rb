module Citron
  # One decode slot: a conversation identity with its own position cursor and
  # share of the KV budget. The graph is single-stream, so slots multiplex it:
  # one slot decodes on the device at a time, and a switch parks the outgoing
  # KV and restores the incoming one. N slots each capped at capacity/N keep
  # the total KV equal to the single-stream budget (2 x 131072 = 262144).
  class Slot
    attr_reader :id, :capacity, :switches
    attr_accessor :key, :position, :save_ms, :restore_ms, :last_used

    def initialize(id, capacity)
      @id, @capacity = id, capacity
      @key = nil
      @position = 0
      @save_ms = @restore_ms = 0.0
      @switches = 0
      @last_used = 0.0
    end

    def used? = !@key.nil? || @position.positive?

    def record_switch(save_ms, restore_ms)
      @save_ms, @restore_ms = save_ms, restore_ms
      @switches += 1
    end

    def to_h
      {id: @id, key: @key, position: @position, n_ctx: @capacity,
       save_ms: @save_ms, restore_ms: @restore_ms, switches: @switches}
    end
  end

  # Fixed N decode slots (grill q4-A: N=2 first increment; dynamic N by queue
  # depth is the q4-B roadmap). A conversation sticks to its slot by key; a
  # new conversation takes a free slot, then the least recently used one.
  class SlotPool
    COUNT = 2

    attr_reader :slots, :active

    def initialize(capacity)
      raise ArgumentError, 'capacity must fit at least one token per slot' if capacity < COUNT
      @slots = Array.new(COUNT) { |i| Slot.new(i, capacity / COUNT) }
      @active = nil
    end

    def acquire(key)
      slot = (key && @slots.find { |s| s.key == key }) ||
             @slots.find { |s| !s.equal?(@active) && !s.used? } ||
             @slots.reject { |s| s.equal?(@active) }.min_by(&:last_used) ||
             @slots.first
      @active = slot
      slot.key = key if key
      slot.last_used = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      slot
    end

    # Attribute a park/restore transition to the active slot so the per-slot
    # save/restore timing is measurable (issue #1 acceptance).
    def record_switch(save_ms, restore_ms)
      slot = @active or return
      slot.record_switch(save_ms, restore_ms)
    end

    def entries
      @slots.map { |slot| slot.to_h.merge(is_processing: slot.equal?(@active)) }
    end
  end
end
