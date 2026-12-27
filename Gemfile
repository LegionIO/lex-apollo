# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

gem 'json_schemer', '~> 2.5', group: :test, require: false
gem 'rubocop-legion'

if ENV['GITHUB_ACTIONS'] == 'true' && ENV['GITHUB_EVENT_NAME'] == 'pull_request'
  companions = %w[legion-llm lex-llm legion-mcp]
  dependency_root = File.expand_path('.ci-dependencies', __dir__)
  missing = companions.reject { |name| File.file?(File.join(dependency_root, name, "#{name}.gemspec")) }
  raise "Incomplete Apollo PR companions: #{missing.join(', ')}" unless missing.empty?

  companions.each do |name|
    dependency_path = File.join(dependency_root, name)
    gem name, path: dependency_path if File.directory?(dependency_path)
  end
end
