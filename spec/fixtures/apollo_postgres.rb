# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'securerandom'
require 'shellwords'
require 'tmpdir'

module ApolloSpecPostgres
  def self.binary(name:)
    paths = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR)
    config = paths.map { |path| File.join(path, 'pg_config') }.find { |path| File.executable?(path) }
    if config
      output, status = Open3.capture2(config, '--bindir')
      paths << output.strip if status.success?
    end
    paths.map { |path| File.join(path, name) }.find { |path| File.executable?(path) }
  end

  def self.command(*)
    stdout, stderr, status = Open3.capture3(*)
    raise "PostgreSQL fixture failed: #{stdout}\n#{stderr}" unless status.success?
  end

  def self.with_database(**)
    root = File.expand_path('../../tmp', __dir__)
    directory = Dir.mktmpdir('postgres-', root)
    socket_created = false
    socket = File.join(root, "p#{SecureRandom.hex(2)}")
    Dir.mkdir(socket, 0o700)
    socket_created = true
    data = File.join(directory, 'data')
    initialized = false
    command(binary(name: 'initdb'), '-D', data, '-A', 'trust', '-U', 'apollo_spec', '--no-locale', '--encoding=UTF8')
    initialized = true
    options = Shellwords.join(['-k', socket, '-h', '', '-p', '5432'])
    command(binary(name: 'pg_ctl'), '-D', data, '-l', File.join(directory, 'server.log'), '-o', options, '-w', '-t', '20', 'start')
    database = Sequel.connect(adapter: 'postgres', host: socket, port: 5432, database: 'postgres', user: 'apollo_spec', max_connections: 4)
    database.extension(:pg_array, :pg_json)
    yield database
  ensure
    database&.disconnect
    begin
      command(binary(name: 'pg_ctl'), '-D', data, '-w', '-t', '20', '-m', 'immediate', 'stop') if initialized
    ensure
      FileUtils.remove_entry(socket) if socket_created && File.directory?(socket)
      FileUtils.remove_entry(directory) if directory && File.directory?(directory)
    end
  end
end
