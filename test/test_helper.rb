# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "pecorino_mk2"

require "minitest/autorun"
require "active_support"
require "active_support/test_case"
require "active_support/core_ext/numeric/time"
require "active_record"
require "securerandom"
require "timeout"
