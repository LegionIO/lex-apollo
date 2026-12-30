# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

gem 'json_schemer', '~> 2.5', group: :test, require: false
gem 'rubocop-legion'

# Use the real sibling producer during local development when available.
data_path = File.expand_path('../../legion-data', __dir__)
gem 'legion-data', path: data_path if File.directory?(data_path)
