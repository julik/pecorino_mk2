# frozen_string_literal: true

require_relative "test_helper"
require "open3"

class TestHelperTest < ActiveSupport::TestCase
  class PlainMinitestHost < Minitest::Test
    include Pecorino::TestHelper

    def self.runnable_methods = [] # Only runs when we want it to

    def test_passing
      assert_same test_pecorino, Pecorino.adapter
    end

    def test_failing
      Pecorino.adapter = Pecorino::Adapters::MemoryAdapter.new
      raise "Oops"
    end
  end

  test "restores the adapter, also if the test fails or assigns another one" do
    before = Pecorino.replace_adapter(real_adapter = Pecorino::Adapters::MemoryAdapter.new)

    assert_predicate PlainMinitestHost.new(:test_passing).run, :passed?
    assert_same real_adapter, Pecorino.adapter
    refute_predicate PlainMinitestHost.new(:test_failing).run, :passed?
    assert_same real_adapter, Pecorino.adapter
  ensure
    Pecorino.replace_adapter(before)
  end

  test "does not define constants which would hide those of the application" do
    constants = PlainMinitestHost.included_modules.select { |mod| mod.name.start_with?("Pecorino") }.flat_map(&:constants)
    assert_equal [:ClassMethods, :MinitestHooks], constants.uniq.sort
  end

  test "does not resolve the default adapter, as there may be no database" do
    before = Pecorino.replace_adapter(nil)
    assert_predicate PlainMinitestHost.new(:test_passing).run, :passed?
    assert_nil Pecorino.replace_adapter(nil)
  ensure
    Pecorino.replace_adapter(before)
  end

  test "works in a Rails application with Minitest" do
    assert_host_passes(/7 runs, .* 0 failures, 0 errors, 0 skips/, "ruby", "rails_minitest.rb")
  end

  test "works in a Rails application with RSpec" do
    assert_host_passes(/12 examples, 0 failures/, "rspec", "rails_rspec.rb")
  end

  test "works with RSpec and without Rails" do
    assert_host_passes(/10 examples, 0 failures/, "rspec", "plain_rspec.rb")
  end

  def assert_host_passes(expected_output, executable, filename)
    output, status = Open3.capture2e({"RAILS_ENV" => "test", "DATABASE_URL" => "sqlite3::memory:"}, "bundle", "exec", executable, File.join(__dir__, "hosts", filename))
    assert_predicate status, :success?, output
    assert_match expected_output, output
  end
end
