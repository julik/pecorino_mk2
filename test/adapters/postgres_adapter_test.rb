# frozen_string_literal: true

require_relative "../test_helper"
require_relative "database_adapter_test_methods"

class PostgresAdapterTest < ActiveSupport::TestCase
  include DatabaseAdapterTestMethods

  def adapter_class
    Pecorino::Adapters::PostgresAdapter
  end

  def model_class
    TestDatabases.postgres
  end
end
