# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "active_record"
require "pecorino_mk2"

REAL_ADAPTER = Pecorino.adapter = Pecorino::Adapters::MemoryAdapter.new
RSpec.configure { |config| config.include Pecorino::TestHelper }

require_relative "shared_rspec_examples"
