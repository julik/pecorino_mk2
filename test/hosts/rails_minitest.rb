# frozen_string_literal: true

require_relative "app"
abort "The railtie must not load ActiveSupport::TestCase" if ActiveSupport.autoload?(:TestCase).nil?
abort "Must not be active outside of tests" unless Pecorino.adapter.equal?(REAL_ADAPTER)

require "minitest/autorun"
require "rails/test_help"

class DefaultTest < ActiveSupport::TestCase
  setup { @adapter_in_setup = Pecorino.adapter }
  teardown { raise "Restored too early" unless Pecorino.adapter.equal?(fake_pecorino) }

  test "uses the test adapter, also in setup" do
    assert_kind_of Pecorino::TestAdapter, Pecorino.adapter
    assert_same fake_pecorino, Pecorino.adapter
    assert_same fake_pecorino, @adapter_in_setup
  end

  # If the state were shared one of these would get blocked
  2.times do |n|
    test "starts without any throttles #{n}" do
      BOOT_THROTTLE.request!
      assert_raises(Pecorino::Throttle::Throttled) { BOOT_THROTTLE.request! }
      travel 2.minutes
      BOOT_THROTTLE.request!
    end
  end
end

class LoginTest < ActionDispatch::IntegrationTest
  test "only invalid logins count" do
    assert_throttle_incremented(key: "login:127.0.0.1") { post "/login", params: {password: "wrong"} }
    assert_response :unauthorized
    refute_throttle_incremented(key: "login:127.0.0.1") { post "/login", params: {password: "correct"} }
    assert_response :ok
  end

  test "refuses further attempts" do
    fake_pecorino.fill!(key: "login:127.0.0.1")
    post "/login", params: {password: "correct"}
    assert_response :too_many_requests
    fake_pecorino.drain!
    post "/login", params: {password: "correct"}
    assert_response :ok
  end

  test "allows 5 attempts, and another one after a while" do
    assert_throttled_after(5) { post "/login", params: {password: "wrong"} }
    travel 30.minutes
    post "/login", params: {password: "wrong"}
    assert_response :unauthorized
  end
end

class RealTestCase < ActiveSupport::TestCase
  use_real_pecorino!
end

class InheritsRealTest < RealTestCase
  test "uses the adapter of the application" do
    assert_same REAL_ADAPTER, Pecorino.adapter
    assert_raises(RuntimeError) { fake_pecorino }
  end
end

class BackToTestAdapterTest < RealTestCase
  use_fake_pecorino!

  test "uses the test adapter" do
    assert_same fake_pecorino, Pecorino.adapter
  end
end

Minitest.after_run do
  abort "Adapter was not restored" unless Pecorino.adapter.equal?(REAL_ADAPTER)
  abort "Tests have used the real adapter" unless BOOT_THROTTLE.able_to_accept?
end
