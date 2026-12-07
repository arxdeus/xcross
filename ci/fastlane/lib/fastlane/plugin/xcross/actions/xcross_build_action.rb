# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_helper"
require_relative "xcross_auth_action"

module Fastlane
  module Actions
    module SharedValues
      XCROSS_OUTPUT_PATH = :XCROSS_OUTPUT_PATH
      XCROSS_IPA_PATH = :XCROSS_IPA_PATH
      XCROSS_APP_PATH = :XCROSS_APP_PATH
      XCROSS_SIGNED_BUNDLE_ID = :XCROSS_SIGNED_BUNDLE_ID
      XCROSS_EXPORT_METHOD = :XCROSS_EXPORT_METHOD
    end

    # Builds a Flutter or Compose Multiplatform iOS app with xcross.
    class XcrossBuildAction < Action
      AUTH_KEYS = %i[api_key api_key_path key_id issuer_id signing_state].freeze

      def self.run(params)
        h = Helper::XcrossHelper
        # A later .app-only build or a failed build must never leave the old
        # IPA selected for xcross_upload.
        ctx = Actions.lane_context
        %i[XCROSS_OUTPUT_PATH XCROSS_IPA_PATH XCROSS_APP_PATH XCROSS_SIGNED_BUNDLE_ID
           XCROSS_EXPORT_METHOD IPA_OUTPUT_PATH DSYM_OUTPUT_PATH].each { |key| ctx.delete(key) }
        ENV.delete("IPA_OUTPUT_PATH")
        ENV.delete("DSYM_OUTPUT_PATH")
        project_dir = File.expand_path(params[:project_dir] || ".")
        UI.user_error!("project_dir #{project_dir} does not exist") unless File.directory?(project_dir)
        framework = params[:framework].to_s
        framework = h.detect_framework(project_dir) if framework.empty? || framework == "auto"
        argv = h.build_args(params, framework)
        distribution = h.distribution?(params)

        if AUTH_KEYS.any? { |k| !h.blank?(params[k]) }
          h.authenticate(params, Actions.lane_context, development_warning: !distribution)
        elsif (params[:sign] || distribution) && Actions.lane_context[SharedValues::APP_STORE_CONNECT_API_KEY]
          UI.message("Signing in with the app_store_connect_api_key from the lane context")
          h.authenticate(params, Actions.lane_context, development_warning: !distribution)
        end
        UI.important(Helper::XcrossHelper::DISTRIBUTION_IDENTITY_WARNING) if distribution && !h.distribution_identity?

        started = Time.now - 1
        output = h.run(argv, env: h.build_env(params), chdir: project_dir, display: h.redact_dart_defines(argv))
        parsed = h.parse_output(output)
        path = parsed[:path] && File.expand_path(parsed[:path], project_dir)
        unless path && File.exist?(path)
          path = h.fallback_artifact(project_dir, ipa: params[:ipa] || distribution, simulator: params[:target_platform].to_s == "simulator", since: started)
        end
        UI.user_error!("xcross finished but no build output was found") unless path

        ctx = Actions.lane_context
        ctx[SharedValues::XCROSS_OUTPUT_PATH] = path
        ctx[SharedValues::XCROSS_EXPORT_METHOD] = h.export_method(params)
        if path.end_with?(".ipa")
          ctx[SharedValues::XCROSS_IPA_PATH] = path
          ctx[SharedValues::IPA_OUTPUT_PATH] = path
          ENV["IPA_OUTPUT_PATH"] = path
        elsif path.end_with?(".app")
          ctx[SharedValues::XCROSS_APP_PATH] = path
        end
        ctx[SharedValues::XCROSS_SIGNED_BUNDLE_ID] = parsed[:signed_bundle_id] if parsed[:signed_bundle_id]
        dsym = h.find_dsym(path)
        if dsym
          ctx[SharedValues::DSYM_OUTPUT_PATH] = dsym
          ENV["DSYM_OUTPUT_PATH"] = dsym
        end
        UI.success("xcross output: #{path}#{parsed[:signed_bundle_id] ? " (signed as #{parsed[:signed_bundle_id]})" : ''}")
        path
      end

      def self.description
        "Build (and optionally sign) a Flutter or Compose Multiplatform iOS app with xcross, on Linux, Windows or macOS"
      end

      def self.details
        "Runs `xcross <flutter|compose> build`. sign: true signs with a DEVELOPMENT profile " \
          "(installs on devices registered to the team). export_method app-store or ad-hoc signs an .ipa " \
          "with an Apple Distribution identity for TestFlight/App Store (upload it with xcross_upload) " \
          "or registered devices."
      end

      def self.authors
        ["Artemis Kushner"]
      end

      def self.available_options
        c = FastlaneCore::ConfigItem
        [
          c.new(key: :framework, env_name: "XCROSS_FRAMEWORK", default_value: "auto",
                verify_block: proc { |v| UI.user_error!("framework must be auto, flutter or compose") unless %w[auto flutter compose].include?(v.to_s) },
                description: "auto (pubspec.yaml → flutter, Gradle → compose), flutter or compose"),
          c.new(key: :project_dir, env_name: "XCROSS_PROJECT_DIR", default_value: ".", description: "Project root"),
          c.new(key: :configuration, env_name: "XCROSS_CONFIGURATION", default_value: "release",
                description: "flutter: debug|profile|release, compose: debug|release"),
          c.new(key: :ipa, env_name: "XCROSS_IPA", type: Boolean, default_value: true, description: "Produce an .ipa (false → .app)"),
          c.new(key: :sign, env_name: "XCROSS_SIGN", type: Boolean, default_value: false,
                description: "Sign with a development profile for udid/device_id"),
          c.new(key: :export_method, env_name: "XCROSS_EXPORT_METHOD", default_value: "development",
                verify_block: proc { |v| UI.user_error!("export_method must be development, app-store or ad-hoc") unless %w[development app-store ad-hoc].include?(v.to_s) },
                description: "development, app-store (TestFlight/App Store, release only) or ad-hoc. " \
                             "app-store/ad-hoc always sign and produce an .ipa"),
          c.new(key: :udid, env_name: "XCROSS_UDID", optional: true, description: "Device UDID to sign for (-u). Need not be connected"),
          c.new(key: :device_id, env_name: "XCROSS_DEVICE_ID", optional: true, description: "Device id or name to sign for (-d)"),
          c.new(key: :target_platform, env_name: "XCROSS_TARGET_PLATFORM", optional: true, description: "iphone or simulator"),
          # flutter
          c.new(key: :target, env_name: "XCROSS_TARGET", optional: true, description: "Flutter entry point (-t)"),
          c.new(key: :flavor, env_name: "XCROSS_FLAVOR", optional: true, description: "Flutter flavor"),
          c.new(key: :build_name, env_name: "XCROSS_BUILD_NAME", optional: true, skip_type_validation: true, description: "Flutter --build-name"),
          c.new(key: :build_number, env_name: "XCROSS_BUILD_NUMBER", optional: true, skip_type_validation: true, description: "Flutter --build-number"),
          c.new(key: :dart_defines, optional: true, skip_type_validation: true, description: "Array of KEY=VALUE or a Hash (repeated --dart-define)"),
          c.new(key: :dart_define_from_file, optional: true, type: Array, description: "Files for --dart-define-from-file"),
          c.new(key: :split_debug_info, env_name: "XCROSS_SPLIT_DEBUG_INFO", optional: true, description: "Flutter --split-debug-info dir"),
          c.new(key: :obfuscate, env_name: "XCROSS_OBFUSCATE", type: Boolean, optional: true, description: "Flutter --obfuscate (requires split_debug_info)"),
          c.new(key: :tree_shake_icons, type: Boolean, optional: true, description: "false → --no-tree-shake-icons"),
          c.new(key: :pub, type: Boolean, optional: true, description: "false → --no-pub"),
          # compose
          c.new(key: :bundle_id, env_name: "XCROSS_COMPOSE_BUNDLE_ID", optional: true, description: "Compose --bundle-id"),
          c.new(key: :app_name, env_name: "XCROSS_APP_NAME", optional: true, description: "Compose --app-name"),
          c.new(key: :entry, env_name: "XCROSS_ENTRY", optional: true, description: "Compose --entry auto|swift|kotlin"),
          c.new(key: :ios_app_dir, env_name: "XCROSS_IOS_APP_DIR", optional: true, description: "Compose --ios-app-dir"),
          # env
          c.new(key: :bundle_id_mode, env_name: "XCROSS_BUNDLE_ID_MODE", optional: true, description: "original|prefixed → XCROSS_BUNDLE_ID"),
          c.new(key: :app_group, env_name: "XCROSS_APP_GROUP", optional: true, description: "Existing App Group → XCROSS_APP_GROUP"),
          c.new(key: :offline, env_name: "XCROSS_OFFLINE_BUILD", type: Boolean, default_value: false, description: "Sign from cache only (XCROSS_OFFLINE=1)"),
          c.new(key: :verbose, env_name: "XCROSS_VERBOSE", type: Boolean, default_value: false, description: "xcross --verbose"),
          c.new(key: :extra_args, type: Array, optional: true, description: "Extra arguments appended to the build command"),
          c.new(key: :xcross_path, env_name: "XCROSS_PATH", optional: true, description: "xcross binary (default: xcross on PATH)")
        ] + XcrossAuthAction.auth_options
      end

      def self.output
        [
          ["XCROSS_OUTPUT_PATH", "The built .ipa/.app"],
          ["XCROSS_IPA_PATH", "The .ipa (also IPA_OUTPUT_PATH)"],
          ["XCROSS_APP_PATH", "The .app"],
          ["XCROSS_SIGNED_BUNDLE_ID", "Bundle id xcross signed as"],
          ["XCROSS_EXPORT_METHOD", "development, app-store or ad-hoc"],
          ["DSYM_OUTPUT_PATH", "dSYM next to the output, when present"]
        ]
      end

      def self.return_value
        "Path to the built .ipa or .app"
      end

      def self.example_code
        [
          'xcross_build(configuration: "release", build_number: ENV["BUILD_NUMBER"])',
          'xcross_build(sign: true, udid: ENV["TEST_DEVICE_UDID"], signing_state: ENV["XCROSS_SIGNING_STATE"], api_key_path: "asc_key.json")',
          'xcross_build(configuration: "release", export_method: "app-store", build_number: ENV["BUILD_NUMBER"])',
          'xcross_build(framework: "compose", project_dir: "composeApp", configuration: "release", bundle_id: "com.example.app")'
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
