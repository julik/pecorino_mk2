# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Gives every test process its own databases, so that multiple test processes can run in parallel.
# The default URLs match the services in compose.yml
module TestDatabases
  DATABASE_NAME = "pecorino_test_#{Process.pid}_#{SecureRandom.hex(2)}"
  POSTGRES_URL = ENV.fetch("PECORINO_POSTGRES_URL", "postgres://postgres:postgres@127.0.0.1:25432")
  MYSQL_ADDRESS = ENV.fetch("PECORINO_MYSQL_URL", "mysql://root:root@127.0.0.1:23306").delete_prefix("mysql://")
  REDIS_URL = ENV.fetch("PECORINO_REDIS_URL", "redis://127.0.0.1:26379")

  class PostgresRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  class TrilogyRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  class Mysql2Record < ActiveRecord::Base
    self.abstract_class = true
  end

  class SqliteRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  def self.postgres
    @postgres ||= PostgresRecord.tap { |model_class| create_on_server(model_class, POSTGRES_URL, "postgres") }
  end

  def self.mysql_via_trilogy
    @mysql_via_trilogy ||= TrilogyRecord.tap { |model_class| create_on_server(model_class, "trilogy://#{MYSQL_ADDRESS}", "mysql", suffix: "_t") }
  end

  def self.mysql_via_mysql2
    @mysql_via_mysql2 ||= Mysql2Record.tap { |model_class| create_on_server(model_class, "mysql2://#{MYSQL_ADDRESS}", "mysql", suffix: "_m") }
  end

  def self.sqlite
    @sqlite ||= SqliteRecord.tap do |model_class|
      dir = Dir.mktmpdir("pecorino")
      owner_pid = Process.pid
      Minitest.after_run { FileUtils.rm_rf(dir) if Process.pid == owner_pid }
      model_class.establish_connection(adapter: "sqlite3", database: File.join(dir, "test.sqlite3"), timeout: 10_000)
    end
  end

  def self.create_on_server(model_class, server_url, maintenance_database, suffix: "")
    database_name = DATABASE_NAME + suffix
    model_class.establish_connection("#{server_url}/#{maintenance_database}")
    model_class.connection_pool.with_connection { |c| c.create_database(database_name) }
    model_class.establish_connection("#{server_url}/#{database_name}")

    Minitest.after_run do
      model_class.establish_connection("#{server_url}/#{maintenance_database}")
      model_class.connection_pool.with_connection { |c| c.drop_database(database_name) }
    end
  end
end
