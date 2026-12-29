# frozen_string_literal: true

require "bundler/gem_tasks"
require "rake/testtask"
require "standard/rake"

Rake::TestTask.new(:test) do |t|
  t.libs << "test"
  t.libs << "lib"
  t.test_files = FileList["test/**/*_test.rb"]
end

desc "Generate the documentation"
task :doc do
  sh "bundle exec yard doc"
end

desc "Generate the RBI and RBS typedefs"
task :generate_typedefs do
  sh "bundle exec sord rbi/pecorino.rbi"
  sh "bundle exec sord rbi/pecorino.rbs"
end

task default: [:test, :standard]

# When building the gem, generate typedefs beforehand,
# so that they get included
Rake::Task["build"].enhance(["generate_typedefs"])
