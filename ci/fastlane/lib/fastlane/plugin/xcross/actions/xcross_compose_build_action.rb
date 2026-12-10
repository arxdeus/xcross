# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_build_support"

module Fastlane
  module Actions
    class XcrossComposeBuildAction < Action
      extend XcrossBuildSupport

      def self.run(params)
        run_build(params, "compose")
      end

      def self.description
        "Build (and optionally sign) a Compose Multiplatform iOS app with xcross, on Linux, Windows or macOS"
      end

      def self.available_options
        c = FastlaneCore::ConfigItem
        build_options(configurations: "debug|release") + [
          c.new(key: :bundle_id, env_name: "XCROSS_COMPOSE_BUNDLE_ID", optional: true, description: "Compose --bundle-id"),
          c.new(key: :app_name, env_name: "XCROSS_APP_NAME", optional: true, description: "Compose --app-name"),
          c.new(key: :entry, env_name: "XCROSS_ENTRY", optional: true, description: "Compose --entry auto|swift|kotlin"),
          c.new(key: :ios_app_dir, env_name: "XCROSS_IOS_APP_DIR", optional: true, description: "Compose --ios-app-dir")
        ]
      end

      def self.example_code
        [
          'xcross_compose_build(project_dir: "composeApp", configuration: "release", bundle_id: "com.example.app")',
          'xcross_compose_build(configuration: "release", export_method: "app-store")'
        ]
      end
    end
  end
end
