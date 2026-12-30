# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "rails"
require "active_record/railtie"
require "pecorino_mk2"

class HostApp < Rails::Application
  config.eager_load = false
  config.logger = Logger.new(nil)
end

REAL_ADAPTER = Pecorino::Adapters::MemoryAdapter.new
Pecorino.adapter = REAL_ADAPTER

# Gets created before any test starts, the way a constant in a model would
BOOT_THROTTLE = Pecorino::Throttle.new(key: "boot", capacity: 1, over_time: 60)

HostApp.initialize!
