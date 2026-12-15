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
# Use an immutable Retcon revision until 0.3.0 is published.
if ENV['RETCON_PATH']
  gem 'retcon', path: ENV.fetch('RETCON_PATH')
else
  gem 'retcon', github: 'lwm-luminx/retcon', ref: '155cc1d5c6f0ae819de375e30af6c1520db57b7c'
end
gem 'rspec', '~> 3.13'
gem 'rubocop', '~> 1.81', require: false
gem 'rubocop-rake', require: false
gem 'rubocop-rspec', require: false
gem 'simplecov', require: false
gem 'sorbet', require: false
