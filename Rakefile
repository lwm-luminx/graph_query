# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'rspec/core/rake_task'
require 'rubocop/rake_task'

RSpec::Core::RakeTask.new(:spec)
RuboCop::RakeTask.new

desc 'Check the RBS signatures parse'
task :rbs do
  sh 'bundle exec rbs collection install'
  sh 'bundle exec rbs -I sig validate'
end

desc 'Check the Sorbet RBI type-checks on its own'
task :rbi do
  # SRB_SKIP_GEM_RBIS: srb would otherwise add this gem's own rbi/ a second time (from Gemfile.lock).
  sh({ 'SRB_SKIP_GEM_RBIS' => '1' },
     'bundle exec srb tc --no-config --typed=strict rbi/graph_query.rbi spec/sorbet/dependencies.rbi')
end

desc 'Build the docs site into site/'
task :docs do
  sh 'ruby bin/build-docs site'
end

task default: %i[spec rubocop rbs rbi]
