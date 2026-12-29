# frozen_string_literal: true

require_relative "../test_helper"
require_relative "database_adapter_test_methods"

class SqliteAdapterTest < ActiveSupport::TestCase
  include DatabaseAdapterTestMethods

  def adapter_class
    Pecorino::Adapters::SqliteAdapter
  end

  def model_class
    TestDatabases.sqlite
  end
end
