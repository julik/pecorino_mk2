# frozen_string_literal: true

require "active_support/core_ext/class/attribute"
require_relative "test_assertions"

# Gives every test its own, empty Pecorino which keeps the throttles in memory. Works with Minitest and with RSpec. If you use Rails
# it gets included automatically, otherwise do it yourself:
#
#     class Minitest::Test
#       include Pecorino::TestHelper
#     end
#
#     RSpec.configure do |config|
#       config.include Pecorino::TestHelper
#     end
#
# Inside of a test you can control it via `test_pecorino`:
#
#     test "allows another attempt after an hour" do
#       post "/login"
#       test_pecorino.travel!(1.hour)
#       post "/login"
#     end
#
# See {Pecorino::TestAssertions} for the assertions and {Pecorino::TestAssertions::RSpecMatchers} for the RSpec matchers
module Pecorino::TestHelper
  include Pecorino::TestAssertions

  module ClassMethods
    # Use the in-memory Pecorino for the tests in this class (or RSpec context), and everything nested in it. This is the default.
    #
    # @return [void]
    def use_test_pecorino!
      self.pecorino_test_adapter_enabled = true
    end

    # Use the Pecorino adapter of your application for the tests in this class (or RSpec context), and everything nested in it
    #
    # @return [void]
    def use_real_pecorino!
      self.pecorino_test_adapter_enabled = false
    end
  end

  module MinitestHooks
    def before_setup
      install_test_pecorino
      super
    end

    def after_teardown
      super
    ensure
      uninstall_test_pecorino
    end
  end

  def self.included(base)
    super
    return if base.respond_to?(:use_test_pecorino!) # A superclass has it already, and may have made its choice

    base.extend(ClassMethods)
    base.class_attribute :pecorino_test_adapter_enabled, instance_accessor: false, default: true

    if defined?(RSpec::Core::ExampleGroup) && base <= RSpec::Core::ExampleGroup
      # "around" also wraps the "before" hooks from the RSpec configuration. rspec-rails would call the Minitest hooks
      # as well, so an example group should only get one of the two.
      base.include(Pecorino::TestAssertions::RSpecMatchers)
      base.around do |example|
        install_test_pecorino
        example.run
      ensure
        uninstall_test_pecorino
      end
    else
      base.include(MinitestHooks)
    end
  end

  private

  # Returns the Pecorino used in this test, for controlling the time and removing throttles
  #
  # @return [Pecorino::TestAdapter]
  def test_pecorino # has to be private, since Minitest runs all public methods starting with "test_"
    @test_pecorino || raise("There is no test_pecorino here, because this test uses the real one. Call use_test_pecorino! in the test class or context")
  end

  def install_test_pecorino
    return unless self.class.pecorino_test_adapter_enabled
    @test_pecorino = Pecorino::TestAdapter.new
    @pecorino_adapter_before_test = Pecorino.replace_adapter(@test_pecorino)
  end

  def uninstall_test_pecorino
    return unless @test_pecorino
    Pecorino.replace_adapter(@pecorino_adapter_before_test)
    @test_pecorino = nil
  end
end
