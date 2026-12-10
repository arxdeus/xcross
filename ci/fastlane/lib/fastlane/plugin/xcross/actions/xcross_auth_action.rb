# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_helper"

module Fastlane
  module Actions
    # Signs xcross in with an App Store Connect API key and/or restores a
    # persisted signing identity exported by xcross_export_signing_state.
    class XcrossAuthAction < Action
      def self.run(params)
        Helper::XcrossHelper.authenticate(params, Actions.lane_context)
      end

      def self.description
        "Sign xcross in with an App Store Connect API key and restore a persisted signing identity"
      end

      def self.details
        "Writes the .p8 to ~/.xcross-ci/AuthKey_<key_id>.p8 (0600) and runs `xcross auth`. " \
          "signing_state restores signing/*/identity and session files into the xcross config dir so CI " \
          "reuses one development certificate instead of minting a new one every run."
      end

      def self.authors
        ["Artemis Kushner"]
      end

      def self.return_value
        "Hash { api_key: Boolean, signing_state: Boolean }"
      end

      # Shared with the build and upload actions.
      def self.auth_options
        [
          FastlaneCore::ConfigItem.new(key: :api_key, env_name: "XCROSS_API_KEY", type: Hash, optional: true, sensitive: true,
                                       conflicting_options: [:api_key_path],
                                       description: "fastlane API key hash (key_id, issuer_id, key, is_key_content_base64). Defaults to the key set by app_store_connect_api_key"),
          FastlaneCore::ConfigItem.new(key: :api_key_path, env_name: "XCROSS_API_KEY_PATH", optional: true, sensitive: true,
                                       conflicting_options: [:api_key],
                                       description: "Path to a fastlane App Store Connect API key JSON file"),
          FastlaneCore::ConfigItem.new(key: :key_id, env_name: "XCROSS_ASC_KEY_ID", optional: true,
                                       description: "App Store Connect Key ID"),
          FastlaneCore::ConfigItem.new(key: :issuer_id, env_name: "XCROSS_ASC_ISSUER_ID", optional: true, sensitive: true,
                                       description: "App Store Connect Issuer ID"),
          FastlaneCore::ConfigItem.new(key: :key_filepath, env_name: "XCROSS_ASC_KEY_FILEPATH", optional: true,
                                       conflicting_options: [:key_content],
                                       description: "Path to AuthKey_<key_id>.p8"),
          FastlaneCore::ConfigItem.new(key: :key_content, env_name: "XCROSS_ASC_KEY_CONTENT", optional: true, sensitive: true,
                                       conflicting_options: [:key_filepath],
                                       description: "Content of the .p8 key (PEM, or base64 with is_key_content_base64)"),
          FastlaneCore::ConfigItem.new(key: :is_key_content_base64, env_name: "XCROSS_ASC_KEY_CONTENT_BASE64", type: Boolean, optional: true, default_value: false,
                                       description: "key_content is base64-encoded"),
          FastlaneCore::ConfigItem.new(key: :signing_state, env_name: "XCROSS_SIGNING_STATE", optional: true, sensitive: true,
                                       description: "Base64 of a signing-state .tar.gz, or a path to the .tar.gz or a base64 file (from xcross_export_signing_state)")
        ]
      end

      def self.available_options
        auth_options + [
          FastlaneCore::ConfigItem.new(key: :xcross_path, env_name: "XCROSS_PATH", optional: true,
                                       description: "xcross binary (default: xcross on PATH)")
        ]
      end

      def self.example_code
        [
          'app_store_connect_api_key(key_id: "ABC123", issuer_id: ENV["ASC_ISSUER_ID"], key_content: ENV["ASC_KEY_P8"])
          xcross_auth(signing_state: ENV["XCROSS_SIGNING_STATE"])',
          'xcross_auth(api_key_path: "fastlane/asc_key.json", signing_state: "secrets/xcross-signing.b64")'
        ]
      end

      def self.category
        :code_signing
      end

      def self.is_supported?(platform)
        platform == :ios
      end
    end
  end
end
