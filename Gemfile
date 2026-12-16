# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# CI tries each supported Active Record.
if (version = ENV.fetch('ACTIVERECORD_VERSION', nil))
  gem 'activerecord', "~> #{version}.0"
  # Older Active Support passes quirks_mode when encoding JSONB defaults.
  gem 'json', '< 3' if Gem::Version.new(version) < Gem::Version.new('8.1')
end

gem 'graphql', '>= 2.3'
gem 'rake', '~> 13.0'
gem 'rbs', '>= 3.9'
# Test a local release candidate before publishing the pair.
gem 'retcon', path: ENV.fetch('RETCON_PATH') if ENV['RETCON_PATH']
gem 'rspec', '~> 3.13'
gem 'rubocop', '~> 1.81', require: false
gem 'rubocop-rake', require: false
gem 'rubocop-rspec', require: false
gem 'simplecov', require: false
gem 'sorbet', require: false
