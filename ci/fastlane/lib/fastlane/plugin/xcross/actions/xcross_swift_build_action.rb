# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_build_support"

module Fastlane
  module Actions
    class XcrossSwiftBuildAction < Action
      extend XcrossBuildSupport

      def self.run(params)
        run_build(params, "swift")
      end

      def self.description
        "Build (and optionally sign) a Swift or Xcode iOS app with xcross, on Linux, Windows or macOS"
      end

      def self.available_options
        c = FastlaneCore::ConfigItem
        build_options(configurations: "debug|release") + [
          c.new(key: :project, env_name: "XCROSS_SWIFT_PROJECT", optional: true,
                description: "Swift/Xcode container (--project: Package.swift, .xcodeproj, or .xcworkspace)"),
          c.new(key: :scheme, env_name: "XCROSS_SCHEME", optional: true, description: "Xcode scheme (--scheme)"),
          c.new(key: :product, env_name: "XCROSS_PRODUCT", optional: true, description: "SwiftPM or Xcode product (--product)"),
          c.new(key: :bundle_id, env_name: "XCROSS_SWIFT_BUNDLE_ID", optional: true, description: "Swift/Xcode --bundle-id"),
          c.new(key: :app_name, env_name: "XCROSS_APP_NAME", optional: true, description: "Swift/Xcode --app-name")
        ]
      end

      def self.example_code
        [
          'xcross_swift_build(configuration: "release", bundle_id: "com.example.app")',
          'xcross_swift_build(project: "App.xcworkspace", scheme: "App", configuration: "release", export_method: "app-store")'
        ]
      end
    end
  end
end
