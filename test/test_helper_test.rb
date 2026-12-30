# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "minitest/mock"

class TestHelperTest < ActiveSupport::TestCase
  class PlainMinitestHost < Minitest::Test
    include Pecorino::TestHelper

    def self.runnable_methods = [] # Only runs when we want it to

    def test_passing
      assert_same fake_pecorino, Pecorino.adapter
    end

    def test_failing
      Pecorino.adapter = Pecorino::Adapters::MemoryAdapter.new
      raise "Oops"
    end
  end

  test "restores the adapter, also if the test fails or assigns another one" do
    before = Pecorino.instance_variable_get(:@adapter)
    Pecorino.adapter = real_adapter = Pecorino::Adapters::MemoryAdapter.new

    assert_predicate PlainMinitestHost.new(:test_passing).run, :passed?
    assert_same real_adapter, Pecorino.adapter
    refute_predicate PlainMinitestHost.new(:test_failing).run, :passed?
    assert_same real_adapter, Pecorino.adapter
  ensure
    Pecorino.adapter = before
  end

  test "does not define constants which would hide those of the application" do
    constants = PlainMinitestHost.included_modules.select { |mod| mod.name.start_with?("Pecorino") }.flat_map(&:constants)
    assert_equal [:ClassMethods, :MinitestHooks], constants.uniq.sort
  end

  test "does not resolve the default adapter, as there may be no database" do
    before = Pecorino.instance_variable_get(:@adapter)
    Pecorino.adapter = nil
    assert_predicate PlainMinitestHost.new(:test_passing).run, :passed?
    assert_nil Pecorino.instance_variable_get(:@adapter)
  ensure
    Pecorino.adapter = before
  end

  class InterleavingHost < Minitest::Test
    include Pecorino::TestHelper

    SERVER_REQUESTS = Queue.new
    SERVER_RESPONSES = Queue.new

    def self.runnable_methods = []

    def test_isolation
      200.times do |n|
        throttle = Pecorino::Throttle.new(key: "shared", capacity: 1, over_time: 3600)
        assert_same fake_pecorino, Thread.new { Fiber.new { Pecorino.adapter }.resume }.value
        assert_throttle_incremented(key: throttle, times: 1) { throttle.request! }
        Thread.pass
        assert_predicate throttle.request, :blocked?
        fake_pecorino.clear!
      end
    end

    def test_server
      SERVER_REQUESTS << true
      assert_same fake_pecorino, SERVER_RESPONSES.pop
    end
  end

  class RealHost < InterleavingHost
    use_real_pecorino!

    def test_real = assert_kind_of(Pecorino::Adapters::MemoryAdapter, Pecorino.adapter)
  end

  test "isolates tests in parallel threads, including the threads and fibers they start" do
    results = 8.times.map { Thread.new { InterleavingHost.new(:test_isolation).run } }.map(&:value)
    assert results.all?(&:passed?), results.flat_map(&:failures).join("\n")
  end

  test "a test with the real adapter does not get the adapter of a test in another thread" do
    before = Pecorino.instance_variable_get(:@adapter)
    Pecorino.adapter = Pecorino::Adapters::MemoryAdapter.new
    slot = Thread.new { Pecorino::TestIsolation.start(Pecorino::TestAdapter.new) }.value
    result = RealHost.new(:test_real).run
    assert_predicate result, :passed?, result.failures.join
  ensure
    Pecorino::TestIsolation.finish(slot)
    Pecorino.adapter = before
  end

  test "a server thread started earlier uses the adapter of the running test, and raises if there are several" do
    server = Thread.new do
      while InterleavingHost::SERVER_REQUESTS.pop
        InterleavingHost::SERVER_RESPONSES << begin
          Pecorino.adapter
        rescue => e
          e
        end
      end
    end
    2.times { assert_predicate InterleavingHost.new(:test_server).run, :passed? }

    slots = 2.times.map { Thread.new { Pecorino::TestIsolation.start(Pecorino::TestAdapter.new) }.value }
    InterleavingHost::SERVER_REQUESTS << true
    assert_match(/parallel threads/, InterleavingHost::SERVER_RESPONSES.pop.message)
  ensure
    slots&.each { |slot| Pecorino::TestIsolation.finish(slot) }
    InterleavingHost::SERVER_REQUESTS << nil
    server.join
  end

  class RefusedHost < Minitest::Test
    include Pecorino::TestHelper

    def self.runnable_methods = []

    def request(n) = n.times { Pecorino::Throttle.new(key: "login", capacity: 1, over_time: 60).request }

    def test_refused
      request(2)
      assert_equal 200, 429
    end

    def test_raising
      request(2)
      raise "Oops"
    end

    def test_not_refused
      request(1)
      flunk "Unrelated"
    end

    def test_travelling
      throttle = Pecorino::Throttle.new(key: "login", capacity: 1, over_time: 60)
      Time.stub(:now, Time.at(1000, 700, :millisecond)) { 2.times { throttle.request } }
      Time.stub(:now, Time.at(1060)) { throttle.request! }
    end

    def test_explained_already
      request(2)
      assert_throttled_after(2) { request(1) }
    end

    def test_filled_something_else
      fake_pecorino.fill!(key: "lgoin")
      fake_pecorino.fill!(key: /signup/)
      Pecorino::Throttle.new(key: "login", capacity: 1, over_time: 60).request
      assert_equal 429, 200
    end

    def test_filled_and_unused
      fake_pecorino.fill!
      flunk "Unrelated"
    end

    def test_filled_after_use
      request(1)
      fake_pecorino.fill!(key: "login")
      flunk "Unrelated"
    end

    def test_filled_and_explained_already
      request(1)
      fake_pecorino.fill!(key: "signup")
      refute_throttled(key: "signup")
    end

    def test_skipped
      request(2)
      skip "Later"
    end
  end

  test "mentions refused requests if the test fails, also after going through Marshal" do
    message = ->(name) { Marshal.load(Marshal.dump(RefusedHost.new(name).run)).failures.first.message }
    note = "Pecorino has refused requests during this test:\n  \"login\": accepted 1 token (once); refused 1 token (once) - the capacity is 1"
    assert_match(/Expected: 200.*#{Regexp.escape(note)}/m, message.call(:test_refused))
    assert_match(/Oops.*#{Regexp.escape(note)}/m, message.call(:test_raising))
    assert_equal "Unrelated", message.call(:test_not_refused)
    assert_equal "Later", message.call(:test_skipped)
    assert_match(/with_usec: true/, message.call(:test_travelling))
    refute_match(/with_usec: true/, message.call(:test_raising))
    refute_match(/has refused requests/, message.call(:test_explained_already))
  end

  test "mentions a fill! which had no effect if the test fails" do
    message = ->(name) { RefusedHost.new(name).run.failures.first.message }
    assert_equal <<~MESSAGE.chomp, message.call(:test_filled_something_else)
      Expected: 429
        Actual: 200

      `fill!` had no effect on throttle "lgoin", as nothing has used it since. Did you mean "login"?
      `fill!` had no effect on a throttle matching /signup/, as nothing has used it since.
      Throttles used during this test:
        "login": accepted 1 token (once)
    MESSAGE
    assert_match(/no effect on any throttle, as nothing has used it since.\nNo throttles were used during this test.\z/, message.call(:test_filled_and_unused))
    assert_match(/no effect on throttle "login", as nothing has used it since.\nThrottles/, message.call(:test_filled_after_use))
    explained = message.call(:test_filled_and_explained_already)
    assert_match(/`fill!` had no effect on throttle "signup"/, explained)
    assert_equal 1, explained.scan("Throttles used during this test:").length
    refute_match(/had no effect/, message.call(:test_refused))
  end

  test "works in a Rails application with Minitest" do
    assert_host_passes(/8 runs, .* 0 failures, 0 errors, 0 skips/, "ruby", "rails_minitest.rb")
  end

  test "works in a Rails application with RSpec" do
    assert_host_passes(/16 examples, 0 failures/, "rspec", "rails_rspec.rb")
  end

  test "works with RSpec and without Rails" do
    assert_host_passes(/14 examples, 0 failures/, "rspec", "plain_rspec.rb")
  end

  test "mentions refused requests with RSpec" do
    output, _status = run_host("rspec", "failing_rspec.rb")
    assert_match(/expected: 200.*Pecorino has refused requests during this test:.*"login": refused 1 token \(once\) - the capacity is 1/m, output)
    assert_match(/`fill!` had no effect on throttle "signup", as nothing has used it since/, output)
  end

  def assert_host_passes(expected_output, executable, filename)
    output, status = run_host(executable, filename)
    assert_predicate status, :success?, output
    assert_match expected_output, output
  end

  def run_host(executable, filename)
    Open3.capture2e({"RAILS_ENV" => "test", "DATABASE_URL" => "sqlite3::memory:"}, "bundle", "exec", executable, File.join(__dir__, "hosts", filename))
  end
end
