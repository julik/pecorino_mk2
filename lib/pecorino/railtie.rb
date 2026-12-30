# frozen_string_literal: true

module Pecorino
  class Railtie < Rails::Railtie
    generators do
      require_relative "install_generator"
    end

    # Neither of the two loads anything unless the test framework is there already
    initializer "pecorino.test_helper" do
      ActiveSupport.on_load(:active_support_test_case) { include Pecorino::TestHelper }
      RSpec.configure { |config| config.include Pecorino::TestHelper } if defined?(RSpec::Core::Configuration)
    end
  end
end
