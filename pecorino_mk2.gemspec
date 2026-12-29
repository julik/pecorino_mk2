# frozen_string_literal: true

require_relative "lib/pecorino/version"

Gem::Specification.new do |spec|
  spec.name = "pecorino_mk2"
  spec.version = Pecorino::VERSION
  spec.authors = ["Julik Tarkhanov"]
  spec.email = ["me@julik.nl"]

  spec.summary = "Database-based rate limiter using leaky buckets"
  spec.description = "Pecorino allows you to define throttles and rate meters for your metered resources, all through your standard DB"
  spec.homepage = "https://github.com/julik/pecorino_mk2"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"

  spec.files = Dir.chdir(__dir__) { Dir["lib/**/*", "rbi/*", "*.md", "LICENSE.txt"].select { |path| File.file?(path) } }
  spec.require_paths = ["lib"]

  spec.add_dependency "activerecord", ">= 7.2"
end
