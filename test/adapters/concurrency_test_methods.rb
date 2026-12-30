# frozen_string_literal: true

# Hammers one bucket from multiple processes. The bucket barely leaks, so the number of accepted fillups is known
# exactly - and will be off if two processes manage to compute from the same level
module ConcurrencyTestMethods
  N_PROCESSES = 6
  N_FILLUPS = 40
  CAPACITY = 100

  def test_concurrent_conditional_fillups_accept_exactly_up_to_capacity
    3.times do
      key = random_key
      n_accepted = in_processes do |adapter|
        N_FILLUPS.times.count do
          adapter.add_tokens_conditionally(key: key, capacity: CAPACITY, leak_rate: 0.0001, n_tokens: 1).last
        end
      end
      assert_equal CAPACITY, n_accepted.sum
    end
  end

  def test_concurrent_fillups_do_not_get_lost
    key = random_key
    in_processes do |adapter|
      N_FILLUPS.times { adapter.add_tokens(key: key, capacity: 1000, leak_rate: 0.0001, n_tokens: 1) }
    end
    level, _ = adapter.state(key: key, capacity: 1000, leak_rate: 0.0001)
    assert_in_delta N_PROCESSES * N_FILLUPS, level, 0.1
  end

  def test_concurrent_reservations_leave_only_those_not_cancelled
    options = {key: random_key, capacity: 1000, leak_rate: 0.0001}
    in_processes do |adapter|
      throttle = Pecorino::Throttle.new(adapter: adapter, **options)
      N_FILLUPS.times { |n| throttle.reserve! { |reservation| reservation.cancel if n.even? } }
    end
    level, _ = adapter.state(**options)
    assert_in_delta N_PROCESSES * N_FILLUPS / 2, level, 0.1
  end

  def test_concurrent_reservations_do_not_exceed_capacity
    options = {key: random_key, capacity: CAPACITY, leak_rate: 0.0001}
    n_accepted = in_processes do |adapter|
      throttle = Pecorino::Throttle.new(adapter: adapter, **options)
      N_FILLUPS.times.count { !throttle.reserve.blocked? }
    end
    assert_equal CAPACITY, n_accepted.sum
  end

  def in_processes
    # The MySQL drivers may close the sockets of others when they garbage collect a connection inherited from the parent
    ActiveRecord::Base.connection_handler.clear_all_connections!(:all)
    readers = N_PROCESSES.times.map do
      reader, writer = IO.pipe
      fork do
        reader.close
        result = begin
          yield(create_adapter)
        rescue => e
          e.full_message(highlight: false)
        end
        writer.write(Marshal.dump(result))
        writer.close
      ensure
        exit!(0) # skips the Minitest hooks inherited from the parent
      end
      writer.close
      reader
    end
    results = readers.map { |reader| Marshal.load(reader.read) }
    Process.waitall
    assert_empty results.grep(String)
    results
  end
end
