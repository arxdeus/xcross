# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane_core/ui/ui"
require "base64"
require "digest"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "rbconfig"
require "rubygems/package"
require "shellwords"
require "stringio"
require "tmpdir"
require "uri"
require "zlib"

module Fastlane
  UI = FastlaneCore::UI unless Fastlane.const_defined?(:UI)

  module Helper
    # Shared logic for the xcross actions. Every xcross invocation goes
    # through #run with an argv array, never a shell string.
    class XcrossHelper
      RELEASES = "https://github.com/arxdeus/xcross/releases".freeze
      USAGE_EXIT_CODE = 64
      STATE_ROOT_FILES = %w[grandslam-session.json local.key anisette-state.json].freeze
      SDK_INFO = File.join("swift-sdks", "xcross-darwin.artifactbundle", "info.json").freeze
      ANSI = /\e\[[0-9;?]*[A-Za-z]/.freeze
      WROTE = /Wrote (?:unsigned )?(.+?\.(?:ipa|app|framework))(?: \(|\s*$|\s+\d)/.freeze
      SIGNED_AS = /\(signed as ([^)\s]+)\)/.freeze

      # ---------------------------------------------------------------- host

      def self.host_os
        case RbConfig::CONFIG["host_os"]
        when /mswin|mingw|cygwin/ then "windows"
        when /darwin/ then "macos"
        else "linux"
        end
      end

      def self.host_arch
        RbConfig::CONFIG["host_cpu"] =~ /arm64|aarch64/ ? "arm64" : "x64"
      end

      def self.windows?
        host_os == "windows"
      end

      def self.ci_home
        File.join(Dir.home, ".xcross-ci")
      end

      # xcross config dir: %APPDATA%\xcross on Windows, else XDG.
      def self.config_dir(env = ENV)
        if windows?
          File.join(env["APPDATA"] || File.join(Dir.home, "AppData", "Roaming"), "xcross")
        else
          base = env["XDG_CONFIG_HOME"].to_s.empty? ? File.join(Dir.home, ".config") : env["XDG_CONFIG_HOME"]
          File.join(base, "xcross")
        end
      end

      def self.xcross_bin(params = nil)
        explicit = params && params[:xcross_path]
        return explicit.to_s unless explicit.to_s.empty?
        return ENV["XCROSS_PATH"] unless ENV["XCROSS_PATH"].to_s.empty?
        "xcross"
      end

      # ------------------------------------------------------------- running

      # Runs argv, streams output, returns the captured (ANSI-stripped) text.
      # Values in +redact+ are masked in the echoed command.
      def self.run(argv, env: {}, chdir: nil, redact: [], quiet: false)
        argv = argv.map(&:to_s)
        shown = argv.map { |a| redact.compact.map(&:to_s).include?(a) ? "********" : a.shellescape }
        UI.command(shown.join(" ")) unless quiet
        child_env = { "NO_COLOR" => "1", "XCROSS_NO_UPDATE_CHECK" => "1" }
        env.each { |k, v| child_env[k.to_s] = v.nil? ? nil : v.to_s }
        opts = {}
        opts[:chdir] = chdir if chdir
        output = +""
        status = nil
        begin
          Open3.popen2e(child_env, *argv, **opts) do |stdin, out, wait|
            stdin.close
            out.each_line do |line|
              clean = line.gsub(ANSI, "")
              output << clean
              UI.command_output(clean.chomp) unless quiet
            end
            status = wait.value
          end
        rescue Errno::ENOENT
          UI.user_error!("Could not run '#{argv.first}': not found. Run xcross_setup first or set xcross_path / XCROSS_PATH.")
        end
        unless status.success?
          code = status.exitstatus
          hint = code == USAGE_EXIT_CODE ? " (usage error: an option is not supported by this xcross version)" : ""
          UI.user_error!("#{shown.first(3).join(' ')} failed with exit code #{code}#{hint}")
        end
        output
      end

      # --------------------------------------------------------------- build

      def self.detect_framework(project_dir)
        return "flutter" if File.exist?(File.join(project_dir, "pubspec.yaml"))
        gradle = %w[settings.gradle settings.gradle.kts build.gradle build.gradle.kts]
        return "compose" if gradle.any? { |f| File.exist?(File.join(project_dir, f)) }
        UI.user_error!("Could not detect the framework in #{project_dir}: no pubspec.yaml or Gradle build. Pass framework: 'flutter' or 'compose'.")
      end

      def self.blank?(v)
        v.nil? || v.to_s.strip.empty?
      end

      def self.dart_define_list(defines)
        case defines
        when nil then []
        when Hash then defines.map { |k, v| "#{k}=#{v}" }
        when String then [defines]
        else Array(defines).map(&:to_s)
        end
      end

      # argv for `xcross [--verbose] <framework> build ...`
      def self.build_args(params, framework)
        mode = (params[:configuration] || "release").to_s
        platform = params[:target_platform].to_s
        validate_build!(params, framework, mode, platform)

        args = [xcross_bin(params)]
        args << "--verbose" if params[:verbose]
        args += [framework, "build"]
        if framework == "flutter"
          args << "--#{mode}"
          args += ["--target", params[:target]] unless blank?(params[:target])
          args += ["--flavor", params[:flavor]] unless blank?(params[:flavor])
          args += ["--build-name", params[:build_name]] unless blank?(params[:build_name])
          args += ["--build-number", params[:build_number]] unless blank?(params[:build_number])
          dart_define_list(params[:dart_defines]).each { |d| args += ["--dart-define", d] }
          Array(params[:dart_define_from_file]).each { |f| args += ["--dart-define-from-file", f] }
          args += ["--split-debug-info", params[:split_debug_info]] unless blank?(params[:split_debug_info])
          args << "--obfuscate" if params[:obfuscate]
          args << "--no-tree-shake-icons" if params[:tree_shake_icons] == false
          args << "--no-pub" if params[:pub] == false
        else
          args += ["--configuration", mode]
          args += ["--bundle-id", params[:bundle_id]] unless blank?(params[:bundle_id])
          args += ["--app-name", params[:app_name]] unless blank?(params[:app_name])
          args += ["--entry", params[:entry]] unless blank?(params[:entry])
          args += ["--ios-app-dir", params[:ios_app_dir]] unless blank?(params[:ios_app_dir])
        end
        args << "--ipa" if params[:ipa]
        args += ["--target-platform", platform] unless platform.empty?
        if params[:sign]
          args << "--sign"
          args += ["-u", params[:udid]] unless blank?(params[:udid])
          args += ["-d", params[:device_id]] unless blank?(params[:device_id])
        end
        (args + Array(params[:extra_args])).map(&:to_s)
      end

      def self.validate_build!(params, framework, mode, platform)
        unless %w[flutter compose].include?(framework)
          UI.user_error!("framework must be auto, flutter or compose, got '#{framework}'")
        end
        modes = framework == "flutter" ? %w[debug profile release] : %w[debug release]
        UI.user_error!("#{framework} configuration must be one of #{modes.join(', ')}, got '#{mode}'") unless modes.include?(mode)
        unless platform.empty? || %w[iphone simulator].include?(platform)
          UI.user_error!("target_platform must be iphone or simulator, got '#{platform}'")
        end
        if params[:sign]
          UI.user_error!("sign: true only works for target_platform iphone (simulator builds are ad-hoc signed)") if platform == "simulator"
          if blank?(params[:udid]) && blank?(params[:device_id])
            UI.user_error!("sign: true needs udid (or device_id): CI has no attached device, and xcross signs a development profile for one registered device")
          end
        end
        if params[:obfuscate] && blank?(params[:split_debug_info])
          UI.user_error!("obfuscate requires split_debug_info")
        end
        flutter_only = %i[target flavor build_name build_number dart_defines dart_define_from_file split_debug_info obfuscate tree_shake_icons pub]
        compose_only = %i[bundle_id app_name entry ios_app_dir]
        wrong = framework == "flutter" ? compose_only : flutter_only
        used = wrong.reject { |k| params[k].nil? || params[k] == [] || (k == :obfuscate && params[k] == false) }
        UI.user_error!("Options #{used.join(', ')} do not apply to #{framework}") unless used.empty?
        if params[:entry] && !%w[auto swift kotlin].include?(params[:entry].to_s)
          UI.user_error!("entry must be auto, swift or kotlin")
        end
      end

      def self.build_env(params)
        env = {}
        unless blank?(params[:bundle_id_mode])
          mode = params[:bundle_id_mode].to_s
          UI.user_error!("bundle_id_mode must be original or prefixed") unless %w[original prefixed].include?(mode)
          env["XCROSS_BUNDLE_ID"] = mode
        end
        env["XCROSS_APP_GROUP"] = params[:app_group].to_s unless blank?(params[:app_group])
        env["XCROSS_OFFLINE"] = "1" if params[:offline]
        env
      end

      # => { path:, signed_bundle_id: } from the last "Wrote ..." line.
      def self.parse_output(text)
        result = { path: nil, signed_bundle_id: nil }
        text.to_s.gsub(ANSI, "").each_line do |line|
          m = WROTE.match(line)
          next unless m
          result[:path] = m[1].strip
          s = SIGNED_AS.match(line)
          result[:signed_bundle_id] = s ? s[1] : nil
        end
        result
      end

      def self.fallback_artifact(project_dir, ipa:, simulator: false)
        dir = File.join(project_dir, "build", simulator ? "xcross-ios-simulator" : "xcross-ios")
        candidates = Dir.glob(File.join(dir, "**", ipa ? "*.ipa" : "*.app"))
        candidates.reject! { |p| p.sub(dir, "").count("/") > 1 && p =~ /\.app\/.+\.app\z/ }
        candidates.max_by { |p| File.mtime(p) }
      end

      def self.find_dsym(output_path)
        return nil unless output_path
        Dir.glob(File.join(File.dirname(output_path), "*.dSYM")).max_by { |p| File.mtime(p) }
      end

      # ---------------------------------------------------------------- auth

      # Normalizes the api_key sources to { key_id:, issuer_id:, key: }.
      def self.resolve_api_key(params, lane_context = {})
        hash = params[:api_key]
        unless blank?(params[:api_key_path])
          path = File.expand_path(params[:api_key_path])
          UI.user_error!("api_key_path #{path} does not exist") unless File.file?(path)
          hash = JSON.parse(File.read(path))
        end
        if hash.nil? && (!blank?(params[:key_id]) || !blank?(params[:issuer_id]))
          content = params[:key_content]
          unless blank?(params[:key_filepath])
            content = File.read(File.expand_path(params[:key_filepath]))
          end
          hash = { key_id: params[:key_id], issuer_id: params[:issuer_id], key: content,
                   is_key_content_base64: params[:is_key_content_base64] }
        end
        if hash.nil? && lane_context
          hash = lane_context[Fastlane::Actions::SharedValues::APP_STORE_CONNECT_API_KEY] if defined?(Fastlane::Actions::SharedValues::APP_STORE_CONNECT_API_KEY)
        end
        return nil if hash.nil?

        h = hash.each_with_object({}) { |(k, v), acc| acc[k.to_sym] = v }
        key_id = h[:key_id].to_s
        issuer_id = h[:issuer_id].to_s
        key = h[:key].to_s
        key = File.read(File.expand_path(h[:filepath])) if key.empty? && !blank?(h[:filepath])
        if h[:is_key_content_base64] == true || h[:is_key_content_base64].to_s == "true"
          key = Base64.decode64(key)
        end
        missing = { "key_id" => key_id, "issuer_id" => issuer_id, "key" => key }.select { |_, v| v.strip.empty? }.keys
        UI.user_error!("App Store Connect API key is missing #{missing.join(', ')}") unless missing.empty?
        UI.user_error!("App Store Connect API key content is not a PEM private key") unless key.include?("PRIVATE KEY")
        UI.user_error!("key_id contains invalid characters") unless key_id =~ /\A[A-Za-z0-9]+\z/
        { key_id: key_id, issuer_id: issuer_id, key: key }
      end

      # xcross stores the absolute path of the .p8, so it lives outside tmp.
      def self.write_p8(key_id, content, dir: ci_home)
        FileUtils.mkdir_p(dir)
        File.chmod(0o700, dir) rescue nil
        path = File.join(dir, "AuthKey_#{key_id}.p8")
        File.open(path, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |f| f.write(content) }
        File.chmod(0o600, path)
        File.expand_path(path)
      end

      def self.auth_args(params, key_id:, issuer_id:, key_path:)
        [xcross_bin(params), "auth", "--issuer-id", issuer_id, "--key-id", key_id, "--private-key", key_path]
      end

      SIGNING_STATE_WARNING = "No signing_state was given: xcross will mint a NEW development certificate " \
        "on this CI run. Apple caps development certificates per team, and when that quota is hit (409) " \
        "xcross revokes every development certificate on the team to make room. Export the identity once " \
        "with xcross_export_signing_state and pass it as signing_state (e.g. from a CI secret).".freeze

      # Restores signing_state and/or logs in with an API key.
      # Returns { api_key: bool, signing_state: bool }.
      def self.authenticate(params, lane_context = {})
        restored = false
        unless blank?(params[:signing_state])
          names = restore_signing_state(params[:signing_state], config_dir)
          restored = true
          if names.include?("grandslam-session.json")
            ENV["XCROSS_SESSION_BINDING"] = "key-only"
            UI.message("Apple ID session restored, XCROSS_SESSION_BINDING=key-only")
          end
          UI.success("Restored xcross signing state (#{names.size} entries) into #{config_dir}")
        end
        key = resolve_api_key(params, lane_context)
        if key
          path = write_p8(key[:key_id], key[:key])
          run(auth_args(params, key_id: key[:key_id], issuer_id: key[:issuer_id], key_path: path),
              redact: [key[:issuer_id]])
          UI.success("xcross is signed in with App Store Connect key #{key[:key_id]}")
          UI.important(SIGNING_STATE_WARNING) unless restored
        end
        UI.user_error!("Nothing to authenticate with: pass api_key, api_key_path, key_id/issuer_id or signing_state") if !key && !restored
        { api_key: !key.nil?, signing_state: restored }
      end

      # ------------------------------------------------------- signing state

      # Reads base64 text, a .tar.gz path, or a path to a base64 file.
      def self.signing_state_bytes(input)
        s = input.to_s.strip
        if s.length < 4096 && !s.include?("\n") && File.file?(File.expand_path(s))
          data = File.binread(File.expand_path(s))
          return data if data.byteslice(0, 2) == "\x1f\x8b".b
          s = data.strip
        end
        bytes = Base64.decode64(s.gsub(/\s+/, ""))
        UI.user_error!("signing_state is neither a .tar.gz file nor base64 of one") unless bytes.byteslice(0, 2) == "\x1f\x8b".b
        bytes
      end

      # Raises unless the entry is an allowed regular file or directory.
      def self.validate_entry!(name, type)
        clean = name.to_s.sub(%r{\A\./}, "")
        UI.user_error!("signing_state: empty entry name") if clean.empty?
        if clean.start_with?("/", "\\") || clean =~ /\A[A-Za-z]:/
          UI.user_error!("signing_state: absolute path '#{name}' is not allowed")
        end
        parts = clean.split(%r{[/\\]}).reject(&:empty?)
        UI.user_error!("signing_state: '#{name}' escapes the config dir") if parts.include?("..") || parts.include?(".")
        unless %i[file directory].include?(type)
          UI.user_error!("signing_state: '#{name}' is a #{type}, only regular files and directories are allowed")
        end
        allowed = parts.first == "signing" || (parts.size == 1 && STATE_ROOT_FILES.include?(parts.first) && type == :file)
        UI.user_error!("signing_state: unexpected entry '#{name}'") unless allowed
        parts.join("/")
      end

      def self.entry_type(entry)
        return :directory if entry.directory?
        return :file if entry.file?
        return :symlink if entry.symlink?
        flag = entry.header.typeflag
        flag == "1" ? :hardlink : :"type #{flag}"
      end

      # Validates everything first, then extracts. Returns member names.
      def self.restore_signing_state(input, dest)
        bytes = signing_state_bytes(input)
        entries = []
        Zlib::GzipReader.wrap(StringIO.new(bytes)) do |gz|
          Gem::Package::TarReader.new(gz) do |tar|
            tar.each do |entry|
              name = validate_entry!(entry.full_name, entry_type(entry))
              entries << [name, entry.directory? ? nil : entry.read.to_s, entry.header.mode]
            end
          end
        end
        UI.user_error!("signing_state archive is empty") if entries.empty?
        FileUtils.mkdir_p(dest)
        entries.each do |name, data, _mode|
          target = File.join(dest, name)
          if data.nil?
            FileUtils.mkdir_p(target)
          else
            FileUtils.mkdir_p(File.dirname(target))
            File.open(target, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |f| f.write(data) }
            File.chmod(0o600, target)
          end
        end
        entries.map(&:first)
      end

      # tar.gz of signing/*/identity plus root session files.
      def self.export_signing_state(src)
        files = []
        Dir.glob(File.join(src, "signing", "*", "identity")).sort.each do |dir|
          next unless File.directory?(dir) && !File.symlink?(dir)
          Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH).sort.each do |p|
            next if File.symlink?(p) || !File.file?(p)
            files << p
          end
        end
        STATE_ROOT_FILES.each do |f|
          p = File.join(src, f)
          files << p if File.file?(p) && !File.symlink?(p)
        end
        UI.user_error!("No signing identity found under #{File.join(src, 'signing')}. Sign once locally (xcross flutter build --sign or run) first.") if files.none? { |p| p.include?("#{File::SEPARATOR}signing#{File::SEPARATOR}") || p.include?("/signing/") }
        io = StringIO.new("".b)
        gz = Zlib::GzipWriter.new(io)
        Gem::Package::TarWriter.new(gz) do |tar|
          files.each do |p|
            rel = p.sub(%r{\A#{Regexp.escape(src)}[/\\]}, "").tr("\\", "/")
            data = File.binread(p)
            tar.add_file_simple(rel, 0o600, data.bytesize) { |t| t.write(data) }
          end
        end
        gz.finish
        [io.string, files.map { |p| p.sub(%r{\A#{Regexp.escape(src)}[/\\]}, "").tr("\\", "/") }]
      end

      # --------------------------------------------------------------- setup

      def self.asset_name(os = host_os, arch = host_arch)
        UI.user_error!("No prebuilt xcross for macOS. Build it with `./install.sh --local` and use version: 'preinstalled'.") if os == "macos"
        "xcross-#{os}-#{arch}.#{os == 'windows' ? 'zip' : 'tar.gz'}"
      end

      def self.asset_url(version, asset)
        if version.to_s.empty? || version == "latest"
          "#{RELEASES}/latest/download/#{asset}"
        else
          "#{RELEASES}/download/#{version}/#{asset}"
        end
      end

      # "<hex> *<name>" or "<hex>  <name>" or bare hex.
      def self.parse_sha256(text)
        hex = text.to_s.strip.split(/\s+/).first.to_s.downcase
        UI.user_error!("Malformed .sha256 file") unless hex =~ /\A[0-9a-f]{64}\z/
        hex
      end

      def self.verify_sha256!(path, expected)
        actual = Digest::SHA256.file(path).hexdigest
        UI.user_error!("SHA-256 mismatch for #{File.basename(path)}: expected #{expected}, got #{actual}") unless actual == expected
        actual
      end

      def self.download(url, dest, limit: 10)
        UI.user_error!("Too many redirects for #{url}") if limit <= 0
        uri = URI(url)
        UI.user_error!("Refusing non-HTTPS download #{url}") unless uri.scheme == "https"
        Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
          req = Net::HTTP::Get.new(uri)
          req["User-Agent"] = "fastlane-plugin-xcross/#{Fastlane::Xcross::VERSION}"
          http.request(req) do |res|
            case res
            when Net::HTTPRedirection
              return download(URI.join(url, res["location"]).to_s, dest, limit: limit - 1)
            when Net::HTTPSuccess
              File.open(dest, "wb") { |f| res.read_body { |chunk| f.write(chunk) } }
            else
              UI.user_error!("Download failed (HTTP #{res.code}): #{url}")
            end
          end
        end
        dest
      end

      def self.sdk_installed?(cfg = config_dir)
        File.file?(File.join(cfg, SDK_INFO))
      end

      def self.xar?(path)
        File.open(path, "rb") { |f| f.read(4) } == "xar!"
      end
    end
  end
end
