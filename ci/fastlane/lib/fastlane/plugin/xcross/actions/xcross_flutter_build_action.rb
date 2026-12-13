# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_build_support"

module Fastlane
  module Actions
    class XcrossFlutterBuildAction < Action
      extend XcrossBuildSupport

      def self.run(params)
        run_build(params, "flutter")
      end

      def self.description
        "Build (and optionally sign) a Flutter iOS app with xcross, on Linux, Windows or macOS"
      end

      def self.available_options
        c = FastlaneCore::ConfigItem
        build_options(configurations: "debug|profile|release") + [
          c.new(key: :target, env_name: "XCROSS_TARGET", optional: true, description: "Flutter entry point (-t)"),
          c.new(key: :flavor, env_name: "XCROSS_FLAVOR", optional: true, description: "Flutter flavor"),
          c.new(key: :build_name, env_name: "XCROSS_BUILD_NAME", optional: true, skip_type_validation: true, description: "Flutter --build-name"),
          c.new(key: :build_number, env_name: "XCROSS_BUILD_NUMBER", optional: true, skip_type_validation: true, description: "Flutter --build-number"),
          c.new(key: :dart_defines, optional: true, skip_type_validation: true, description: "Array of KEY=VALUE or a Hash (repeated --dart-define)"),
          c.new(key: :dart_define_from_file, optional: true, type: Array, description: "Files for --dart-define-from-file"),
          c.new(key: :split_debug_info, env_name: "XCROSS_SPLIT_DEBUG_INFO", optional: true, description: "Flutter --split-debug-info dir"),
          c.new(key: :obfuscate, env_name: "XCROSS_OBFUSCATE", type: Boolean, optional: true, description: "Flutter --obfuscate (requires split_debug_info)"),
          c.new(key: :tree_shake_icons, type: Boolean, optional: true, description: "false → --no-tree-shake-icons"),
          c.new(key: :pub, type: Boolean, optional: true, description: "false → --no-pub")
        ]
      end

      def self.example_code
        [
          'xcross_flutter_build(configuration: "release", build_number: ENV["BUILD_NUMBER"])',
          'xcross_flutter_build(sign: true, udid: ENV["TEST_DEVICE_UDID"], signing_state: ENV["XCROSS_SIGNING_STATE"], api_key_path: "asc_key.json")',
          'xcross_flutter_build(configuration: "release", export_method: "app-store", build_number: ENV["BUILD_NUMBER"])'
        ]
      end
    end
  end
end
