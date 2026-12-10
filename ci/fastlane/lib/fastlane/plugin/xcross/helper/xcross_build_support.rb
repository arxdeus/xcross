# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "xcross_helper"
require_relative "../actions/xcross_auth_action"

module Fastlane
  module Actions
    module SharedValues
      XCROSS_OUTPUT_PATH = :XCROSS_OUTPUT_PATH
      XCROSS_IPA_PATH = :XCROSS_IPA_PATH
      XCROSS_APP_PATH = :XCROSS_APP_PATH
      XCROSS_SIGNED_BUNDLE_ID = :XCROSS_SIGNED_BUNDLE_ID
      XCROSS_EXPORT_METHOD = :XCROSS_EXPORT_METHOD
    end

    module XcrossBuildSupport
      AUTH_KEYS = %i[api_key api_key_path key_id issuer_id signing_state].freeze

      def run_build(params, framework)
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
        argv = h.build_args(params, framework)
        distribution = h.distribution?(params)

        if AUTH_KEYS.any? { |k| !h.blank?(params[k]) }
          h.authenticate(params, ctx, development_warning: !distribution)
        elsif (params[:sign] || distribution) && ctx[SharedValues::APP_STORE_CONNECT_API_KEY]
          UI.message("Signing in with the app_store_connect_api_key from the lane context")
          h.authenticate(params, ctx, development_warning: !distribution)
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

      def details
        "sign: true signs with a DEVELOPMENT profile " \
          "(installs on devices registered to the team). export_method app-store or ad-hoc signs an .ipa " \
          "with an Apple Distribution identity for TestFlight/App Store (upload it with xcross_upload) " \
          "or registered devices."
      end

      def authors
        ["Artemis Kushner"]
      end

      def build_options(configurations:)
        c = FastlaneCore::ConfigItem
        [
          c.new(key: :project_dir, env_name: "XCROSS_PROJECT_DIR", default_value: ".", description: "Project root"),
          c.new(key: :configuration, env_name: "XCROSS_CONFIGURATION", default_value: "release",
                description: configurations),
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
          c.new(key: :bundle_id_mode, env_name: "XCROSS_BUNDLE_ID_MODE", optional: true, description: "original|prefixed → XCROSS_BUNDLE_ID"),
          c.new(key: :app_group, env_name: "XCROSS_APP_GROUP", optional: true, description: "Existing App Group → XCROSS_APP_GROUP"),
          c.new(key: :offline, env_name: "XCROSS_OFFLINE_BUILD", type: Boolean, default_value: false, description: "Sign from cache only (XCROSS_OFFLINE=1)"),
          c.new(key: :verbose, env_name: "XCROSS_VERBOSE", type: Boolean, default_value: false, description: "xcross --verbose"),
          c.new(key: :extra_args, type: Array, optional: true, description: "Extra arguments appended to the build command"),
          c.new(key: :xcross_path, env_name: "XCROSS_PATH", optional: true, description: "xcross binary (default: xcross on PATH)")
        ] + XcrossAuthAction.auth_options
      end

      def output
        [
          ["XCROSS_OUTPUT_PATH", "The built .ipa/.app"],
          ["XCROSS_IPA_PATH", "The .ipa (also IPA_OUTPUT_PATH)"],
          ["XCROSS_APP_PATH", "The .app"],
          ["XCROSS_SIGNED_BUNDLE_ID", "Bundle id xcross signed as"],
          ["XCROSS_EXPORT_METHOD", "development, app-store or ad-hoc"],
          ["DSYM_OUTPUT_PATH", "dSYM next to the output, when present"]
        ]
      end

      def return_value
        "Path to the built .ipa or .app"
      end

      def category
        :building
      end

      def is_supported?(platform)
        platform == :ios
      end

      private :run_build, :build_options
    end
  end
end
