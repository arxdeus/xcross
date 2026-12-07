# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_helper"

module Fastlane
  module Actions
    module SharedValues
      XCROSS_VERSION = :XCROSS_VERSION
      XCROSS_BIN_DIR = :XCROSS_BIN_DIR
    end

    # Installs (or verifies) the xcross CLI, runs host setup and installs the
    # Darwin SDK from an Xcode .xip.
    class XcrossSetupAction < Action
      def self.run(params)
        h = Helper::XcrossHelper
        version = h.normalize_version(params[:version])
        if version == "preinstalled"
          bin = h.xcross_bin(params)
        else
          bin_dir = install(params, version)
          bin = File.join(bin_dir, h.windows? ? "xcross.exe" : "xcross")
          ENV["XCROSS_PATH"] = bin
          Actions.lane_context[SharedValues::XCROSS_BIN_DIR] = bin_dir
        end
        installed = h.run([bin, "--version"], quiet: true).strip
        UI.success("xcross #{installed}")
        Actions.lane_context[SharedValues::XCROSS_VERSION] = installed

        h.ensure_swift(params[:swift_version].to_s)
        if params[:host_setup]
          dirs = h.host_setup(bin)
          UI.message("Added to PATH: #{dirs.join(', ')}") unless dirs.empty?
        end
        install_sdk(bin, params) unless h.blank?(params[:xcode_xip])
        installed
      end

      def self.install(params, version)
        h = Helper::XcrossHelper
        asset = h.asset_name
        dir = File.expand_path(params[:install_dir] || File.join(h.ci_home, "xcross"))
        url = h.asset_url(version, asset)
        Dir.mktmpdir("xcross-setup") do |tmp|
          archive = File.join(tmp, asset)
          UI.message("Downloading #{url}")
          h.download(url, archive)
          h.download("#{url}.sha256", "#{archive}.sha256")
          sum = h.verify_sha256!(archive, h.parse_sha256(File.read("#{archive}.sha256")))
          UI.message("SHA-256 verified: #{sum}")
          FileUtils.rm_rf(dir)
          FileUtils.mkdir_p(dir)
          h.run(["tar", asset.end_with?(".zip") ? "-xf" : "-xzf", archive, "-C", dir], quiet: true)
        end
        bin_dir = File.join(dir, "bin")
        UI.user_error!("Archive did not contain bin/xcross") unless File.directory?(bin_dir)
        h.prepend_path([bin_dir])
        bin_dir
      end

      def self.install_sdk(bin, params)
        h = Helper::XcrossHelper
        if h.sdk_installed? && !params[:force_sdk]
          UI.message("Darwin SDK already installed in #{h.config_dir}, skipping (force_sdk: true to reinstall)")
          return
        end
        source = params[:xcode_xip].to_s
        if source =~ %r{\Ahttps?://}i
          Dir.mktmpdir("xcross-xip") do |tmp|
            xip = File.join(tmp, "Xcode.xip")
            UI.message("Downloading Xcode .xip")
            h.download(source, xip)
            sdk_install(h, bin, xip)
          end
        else
          path = File.expand_path(source)
          UI.user_error!("xcode_xip #{path} does not exist") unless File.exist?(path)
          sdk_install(h, bin, path)
        end
      end

      def self.sdk_install(h, bin, path)
        if File.file?(path) && !h.xar?(path)
          UI.user_error!("#{File.basename(path)} is not an Xcode .xip (missing xar! header)")
        end
        h.run([bin, "sdk", "install", path])
      end

      def self.description
        "Install the xcross CLI, run host setup and install the Darwin SDK"
      end

      def self.details
        "Downloads the release asset for this Linux/Windows host from GitHub, verifies its .sha256 and " \
          "prepends <install_dir>/bin to PATH. There is no macOS asset: build xcross with " \
          "`./install.sh --local` and use version: 'preinstalled'."
      end

      def self.authors
        ["Artemis Kushner"]
      end

      def self.available_options
        [
          FastlaneCore::ConfigItem.new(key: :version, env_name: "XCROSS_VERSION", default_value: "latest",
                                       description: "Release tag (v2.2.0 or 2.2.0), a major (v2 = newest v2.x.y), 'latest', or 'preinstalled' to only verify xcross"),
          FastlaneCore::ConfigItem.new(key: :install_dir, env_name: "XCROSS_INSTALL_DIR", optional: true,
                                       description: "Install directory (default ~/.xcross-ci/xcross)"),
          FastlaneCore::ConfigItem.new(key: :host_setup, env_name: "XCROSS_HOST_SETUP", type: Boolean, default_value: false,
                                       description: "Run `xcross setup --yes` (clang, lld, Swift deps)"),
          FastlaneCore::ConfigItem.new(key: :swift_version, env_name: "XCROSS_CI_SWIFT_VERSION", default_value: "6.4.0",
                                       description: "Linux: install this Swift release (gpg-verified) when missing. Windows: exported as XCROSS_SWIFT_VERSION for host_setup. 'skip' disables"),
          FastlaneCore::ConfigItem.new(key: :xcode_xip, env_name: "XCROSS_XCODE_XIP", optional: true, sensitive: true,
                                       description: "Local path or https URL of an Xcode .xip for `xcross sdk install`"),
          FastlaneCore::ConfigItem.new(key: :force_sdk, env_name: "XCROSS_FORCE_SDK", type: Boolean, default_value: false,
                                       description: "Reinstall the Darwin SDK even when present"),
          FastlaneCore::ConfigItem.new(key: :xcross_path, env_name: "XCROSS_PATH", optional: true,
                                       description: "xcross binary for version: 'preinstalled'")
        ]
      end

      def self.output
        [["XCROSS_VERSION", "`xcross --version` output"], ["XCROSS_BIN_DIR", "Directory added to PATH"]]
      end

      def self.return_value
        "The installed xcross version string"
      end

      def self.example_code
        [
          'xcross_setup',
          'xcross_setup(version: "v2.2.0", host_setup: true, xcode_xip: ENV["XCODE_XIP_URL"])',
          'xcross_setup(version: "preinstalled")'
        ]
      end

      def self.category
        :building
      end

      def self.is_supported?(platform)
        platform == :ios
      end
    end
  end
end
