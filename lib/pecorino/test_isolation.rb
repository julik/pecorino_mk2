# frozen_string_literal: true

# Gives every running test its own `Pecorino.adapter`, so that tests can run in parallel threads. The adapter is found via the storage of
# the current Fiber, which threads and fibers started by the test inherit. Gets activated by {Pecorino::TestHelper}, and is not
# there in production.
#
# @api private
module Pecorino::TestIsolation
  # What `Pecorino.adapter` is in one test. Without an adapter it is the one of the application.
  Slot = Struct.new(:adapter)

  STORAGE_KEY = :pecorino_test_slot
  private_constant :STORAGE_KEY

  @running = {}.compare_by_identity
  @mutex = Mutex.new

  # Takes precedence over the methods of the Pecorino module. An adapter assigned in a test is gone once the test ends.
  module AdapterOverride
    def adapter
      Pecorino::TestIsolation.current_slot&.adapter || super
    end

    def adapter=(adapter)
      slot = Pecorino::TestIsolation.current_slot
      slot ? slot.adapter = adapter : super
    end
  end

  def self.start(adapter)
    Pecorino.singleton_class.prepend(AdapterOverride)
    slot = Slot.new(adapter)
    @mutex.synchronize { @running[slot] = true }
    Fiber[STORAGE_KEY] = slot
  end

  def self.finish(slot)
    @mutex.synchronize { @running.delete(slot) }
    Fiber[STORAGE_KEY] = nil if Fiber[STORAGE_KEY].equal?(slot)
  end

  def self.current_slot
    own_slot = Fiber[STORAGE_KEY]
    @mutex.synchronize do
      return own_slot if own_slot && @running.key?(own_slot)
      # A thread which was not started by this test, such as the web server of the system tests
      return @running.keys.first if @running.length < 2
    end
    raise "Several tests are running in parallel threads, and we can't tell which one of them this thread belongs to. " \
      "It was started outside of these tests, likely as a part of a server or a thread pool they share. Run these tests in processes instead."
  end
end
