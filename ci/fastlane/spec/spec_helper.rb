# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))

require "fastlane"
require "fastlane/plugin/xcross"
require "tmpdir"

Fastlane.load_actions

module XcrossSpecHelpers
  FakeStatus = Struct.new(:exitstatus) do
    def success?
      exitstatus.zero?
    end
  end

  ENV_KEYS = %w[HOME XDG_CONFIG_HOME XCROSS_PATH XCROSS_SESSION_BINDING IPA_OUTPUT_PATH DSYM_OUTPUT_PATH PATH].freeze

  # Stubs Open3.popen2e: records every call and yields +output+ / +code+.
  def stub_xcross(output: "", code: 0, calls: [])
    allow(Open3).to receive(:popen2e) do |*args, **opts, &blk|
      env = args.first.is_a?(Hash) ? args.shift : {}
      calls << { env: env, argv: args, opts: opts }
      blk.call(StringIO.new, StringIO.new(output), double(value: FakeStatus.new(code)))
    end
    calls
  end

  def config(action, values)
    FastlaneCore::Configuration.create(action.available_options, values)
  end

  def tar_gz(entries)
    io = StringIO.new("".b)
    gz = Zlib::GzipWriter.new(io)
    Gem::Package::TarWriter.new(gz) do |tar|
      entries.each do |name, kind, data|
        case kind
        when :file then tar.add_file_simple(name, 0o600, data.to_s.bytesize) { |t| t.write(data.to_s) }
        when :dir then tar.mkdir(name, 0o700)
        when :symlink then tar.add_symlink(name, data, 0o777)
        end
      end
    end
    gz.finish
    io.string
  end

  PEM_KEY = "-----BEGIN PRIVATE KEY-----\nMIGT\n-----END PRIVATE KEY-----\n".freeze
end

RSpec.configure do |c|
  c.include XcrossSpecHelpers
  c.before do
    %i[command command_output message success important verbose].each do |m|
      allow(FastlaneCore::UI).to receive(m)
    end
    Fastlane::Actions.lane_context.clear
  end
  c.around do |ex|
    Dir.mktmpdir("xcross-spec") do |home|
      old = ENV.to_h.slice(*XcrossSpecHelpers::ENV_KEYS)
      ENV["HOME"] = home
      ENV["XDG_CONFIG_HOME"] = File.join(home, "cfg")
      %w[XCROSS_PATH XCROSS_SESSION_BINDING].each { |k| ENV.delete(k) }
      begin
        ex.run
      ensure
        XcrossSpecHelpers::ENV_KEYS.each { |k| old.key?(k) ? ENV[k] = old[k] : ENV.delete(k) }
      end
    end
  end
end

PEM = XcrossSpecHelpers::PEM_KEY
