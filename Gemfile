# frozen_string_literal: true

source "https://rubygems.org"

gemspec

# CI sets this to test with a specific Rails version, "~> 7.2.0" for example
gem "activerecord", ENV["RAILS_VERSION"] if ENV["RAILS_VERSION"]

gem "minitest", "~> 5.0"
gem "mysql2"
gem "pg"
gem "rake", "~> 13.0"
gem "redis", "~> 5"
gem "rspec-rails"
gem "sqlite3"
gem "standard"
gem "trilogy"
gem "timecop", require: false

group :docs do
  gem "redcarpet"
  gem "prism", "< 2" # sord cannot parse the typedefs shipped with 2.x
  gem "sord"
  gem "yard"
end
