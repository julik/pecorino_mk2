# frozen_string_literal: true

require_relative "test_helper"
require "action_controller"
require "rack/mock"

class RateLimitStoreTest < ActiveSupport::TestCase
  setup { @adapter = Pecorino::Adapters::MemoryAdapter.new }

  def store(**options)
    Pecorino::RateLimitStore.new(adapter: @adapter, **options)
  end

  def controller_with_rate_limit(**options, &blk)
    Class.new(ActionController::Base) do
      def self.controller_path = "tests"
      rate_limit(with: -> { head :too_many_requests }, **options)
      define_method(:index) { head :ok }
      class_eval(&blk) if blk
    end
  end

  def statuses(controller, n_requests, ip: "10.0.0.1")
    n_requests.times.map do
      env = Rack::MockRequest.env_for("/", "REMOTE_ADDR" => ip)
      controller.action(:index).call(env).first
    end
  end

  test "allows exactly the permitted number of requests in a controller" do
    controller = controller_with_rate_limit(to: 3, within: 60, store: store)
    assert_equal [200, 200, 200, 429, 429], statuses(controller, 5)
    assert_equal [200], statuses(controller, 1, ip: "10.0.0.2")
  end

  test "allows requests again after the time window has passed" do
    controller = controller_with_rate_limit(to: 2, within: 0.5, store: store)
    assert_equal [200, 200, 429], statuses(controller, 3)
    sleep 0.6
    assert_equal [200, 200, 429], statuses(controller, 3)
  end

  test "uses the block_for of the store" do
    controller = controller_with_rate_limit(to: 1, within: 0.1, store: store(block_for: 60))
    assert_equal [200, 429], statuses(controller, 2)
    sleep 0.2 # The bucket is empty by now, but the block is still there
    assert_equal [429], statuses(controller, 1)
  end

  test "sends the default response of Rails" do
    limited_store = store
    controller = Class.new(ActionController::Base) do
      def self.controller_path = "tests"
      rate_limit to: 1, within: 60, store: limited_store
      define_method(:index) { head :ok }
    end
    assert_equal [200], statuses(controller, 1)
    status = begin
      statuses(controller, 1).first
    rescue => e # Rails 8.1 raises, and the middleware translates the exception
      ActionDispatch::ExceptionWrapper.status_code_for_exception(e.class.name)
    end
    assert_equal 429, status
  end

  test "instruments the refused request" do
    controller = controller_with_rate_limit(to: 1, within: 60, store: store)
    payloads = []
    ActiveSupport::Notifications.subscribed(->(*, payload) { payloads << payload }, "rate_limit.action_controller") do
      statuses(controller, 2)
    end
    assert_equal 1, payloads.length
    assert_equal "2", payloads.first[:count].to_s if payloads.first.key?(:count) # since Rails 8.1
  end

  test "makes just one request to the throttle no matter how often the count is compared" do
    count = store.increment("k", 1, expires_in: 60)
    3.times { refute_operator count, :>, 1 }
    assert_operator store.increment("k", 1, expires_in: 60), :>, 1
  end

  test "refuses everything if the limit is 0" do
    assert_operator store.increment("k", 1, expires_in: 60), :>, 0
  end

  test "shares the block with a Throttle of the same key" do
    assert_operator store.increment("k", 2, expires_in: 60), :>, 1
    refute_predicate Pecorino::Throttle.new(key: "k", capacity: 1, over_time: 60, adapter: @adapter), :able_to_accept?
  end

  test "uses the adapter configured at the time of the request" do
    previous_adapter = Pecorino.instance_variable_get(:@adapter)
    late_store = Pecorino::RateLimitStore.new
    Pecorino.adapter = @adapter
    assert_operator late_store.increment("k", 2, expires_in: 60), :>, 1
    assert @adapter.blocked_until(key: "k")
  ensure
    Pecorino.adapter = previous_adapter
  end
end
