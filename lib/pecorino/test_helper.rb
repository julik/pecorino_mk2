# frozen_string_literal: true

require "active_support/core_ext/class/attribute"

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
# See {Pecorino::TestAssertions::Minitest} for the assertions and {Pecorino::TestAssertions::RSpec} for the RSpec matchers
module Pecorino::TestHelper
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
      failures.grep_v(::Minitest::Skip).each do |failure|
        note = Pecorino::TestAssertions::FailureNote.for(@test_pecorino, failure.message) if @test_pecorino
        failure.extend(Pecorino::TestAssertions::FailureNote::Message).pecorino_note = note if note
      end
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
      base.include(Pecorino::TestAssertions::RSpec)
      base.around do |example|
        install_test_pecorino
        example.run
        note = Pecorino::TestAssertions::FailureNote.for(@test_pecorino, example.exception.message) if example.exception && @test_pecorino
        example.metadata[:extra_failure_lines] = [*example.metadata[:extra_failure_lines], "", *note.lines(chomp: true)] if note
      ensure
        uninstall_test_pecorino
      end
    else
      base.include(Pecorino::TestAssertions::Minitest)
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
    @test_pecorino = Pecorino::TestAdapter.new if self.class.pecorino_test_adapter_enabled
    @pecorino_test_slot = Pecorino::TestIsolation.start(@test_pecorino)
  end

  def uninstall_test_pecorino
    Pecorino::TestIsolation.finish(@pecorino_test_slot) if @pecorino_test_slot
    @pecorino_test_slot = @test_pecorino = nil
  end
end
