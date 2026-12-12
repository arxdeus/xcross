# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_build_support"

module Fastlane
  module Actions
    module SharedValues
      XCROSS_UPLOAD_ID = :XCROSS_UPLOAD_ID
    end

    # Uploads a signed .ipa to App Store Connect (TestFlight) with
    # `xcross upload`, which uses Apple's Build Uploads API and so needs no
    # Xcode, altool or Transporter on the CI host.
    class XcrossUploadAction < Action
      AUTH_KEYS = %i[api_key api_key_path key_id issuer_id signing_state].freeze

      def self.run(params)
        h = Helper::XcrossHelper
        ctx = Actions.lane_context
        # Never leave the previous upload id attached to a dry run or failure.
        ctx.delete(SharedValues::XCROSS_UPLOAD_ID)
        ipa = params[:ipa] || ctx[SharedValues::XCROSS_IPA_PATH] || ctx[SharedValues::IPA_OUTPUT_PATH]
        UI.user_error!("No .ipa to upload: pass ipa or run xcross_flutter_build, xcross_compose_build or xcross_swift_build with export_method app-store first") if h.blank?(ipa)
        built_method = ctx[SharedValues::XCROSS_EXPORT_METHOD]
        if params[:ipa].nil? && ipa == ctx[SharedValues::XCROSS_IPA_PATH] && built_method && built_method != "app-store"
          UI.user_error!("The last xcross build used export_method #{built_method}; App Store Connect only accepts app-store builds. Build with export_method: \"app-store\" or pass ipa")
        end
        ipa = File.expand_path(ipa.to_s)
        UI.user_error!("ipa #{ipa} does not exist") unless File.file?(ipa)
        if !h.blank?(params[:timeout]) && params[:timeout].to_i <= 0
          UI.user_error!("timeout must be a positive number of minutes")
        end

        if AUTH_KEYS.any? { |k| !h.blank?(params[k]) }
          h.authenticate(params, ctx, development_warning: false)
        elsif !h.signed_in? && ctx[SharedValues::APP_STORE_CONNECT_API_KEY]
          UI.message("Signing in with the app_store_connect_api_key from the lane context")
          h.authenticate(params, ctx, development_warning: false)
        end

        output = h.run(h.upload_args(params, ipa))
        id = h.parse_upload_id(output)
        ctx[SharedValues::XCROSS_UPLOAD_ID] = id if id
        UI.success(params[:dry_run] ? "xcross upload dry run passed" : "Uploaded #{File.basename(ipa)}#{id ? " (upload #{id})" : ''}")
        id
      end

      def self.description
        "Upload a signed .ipa to App Store Connect / TestFlight with xcross, on Linux, Windows or macOS"
      end

      def self.details
        "Runs `xcross upload`, which sends the .ipa through Apple's Build Uploads API with the App Store " \
          "Connect API key saved by xcross_auth. The app record must already exist in App Store Connect. " \
          "With wait (default) the lane waits for Apple's upload-processing verdict and fails on upload errors. " \
          "The related build can still be processing before it is ready in TestFlight."
      end

      def self.authors
        ["Artemis Kushner"]
      end

      def self.available_options
        c = FastlaneCore::ConfigItem
        [
          c.new(key: :ipa, env_name: "XCROSS_UPLOAD_IPA", optional: true,
                description: "The .ipa (default: the one from the last xcross build or IPA_OUTPUT_PATH)"),
          c.new(key: :app_id, env_name: "XCROSS_APP_STORE_APP_ID", optional: true, skip_type_validation: true,
                description: "App Store Connect app id (default: looked up by bundle id)"),
          c.new(key: :wait, env_name: "XCROSS_UPLOAD_WAIT", type: Boolean, default_value: true,
                description: "Wait for App Store Connect to finish processing the upload"),
          c.new(key: :timeout, env_name: "XCROSS_UPLOAD_TIMEOUT", type: Integer, default_value: 30,
                description: "Minutes to wait for processing"),
          c.new(key: :dry_run, env_name: "XCROSS_UPLOAD_DRY_RUN", type: Boolean, default_value: false,
                description: "Check the .ipa and look up the app without uploading"),
          c.new(key: :xcross_path, env_name: "XCROSS_PATH", optional: true, description: "xcross binary (default: xcross on PATH)")
        ] + XcrossAuthAction.auth_options
      end

      def self.output
        [["XCROSS_UPLOAD_ID", "App Store Connect build upload id"]]
      end

      def self.return_value
        "The build upload id, when xcross printed one"
      end

      def self.example_code
        [
          "xcross_upload",
          'xcross_upload(ipa: "build/xcross-ios/Runner.ipa", app_id: "1234567890", wait: false)'
        ]
      end

      def self.category
        :beta
      end

      def self.is_supported?(platform)
        platform == :ios
      end
    end
  end
end
