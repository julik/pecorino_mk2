# frozen_string_literal: true

require "timecop"

# Replaces all clocks of the computer. Rails and Timecop work on top of it like they do with the actual ones.
class FakeClocks
  SECOND = 1_000_000_000
  attr_reader :monotonic, :reads

  def initialize(wall: Time.utc(2016, 12, 31, 23, 59, 58) + 0.7, tick: 100)
    @wall = (wall.to_r * SECOND).to_i
    @monotonic = 5_000 * SECOND
    @tick = tick # Reading a clock takes time
    @reads = 0
    @steps = {}
  end

  def install
    clocks = self
    @original = Time.method(:now_without_mock_time)
    Time.define_singleton_method(:now_without_mock_time) { clocks.read_wall_time }
  end

  def uninstall
    Time.define_singleton_method(:now_without_mock_time, @original)
  end

  def read_wall_time
    Time.at(0, read(Process::CLOCK_REALTIME), :nsec)
  end

  def read(clock_id)
    pass_nanoseconds(@tick)
    value = (clock_id == Process::CLOCK_REALTIME) ? @wall : @monotonic
    @reads += 1
    @steps.delete(@reads)&.call
    value
  end

  def pass(seconds, smear: 0)
    @wall += (seconds * smear * SECOND).round
    pass_nanoseconds((seconds * SECOND).round)
  end

  def step(seconds)
    @wall += (seconds * SECOND).round
  end

  # Does something right after the clocks have been read this many times from now
  def after_reads(count, &action)
    @steps[@reads + count] = action
  end

  private

  def pass_nanoseconds(nanoseconds)
    @wall += nanoseconds
    @monotonic += nanoseconds
  end
end
