# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_helper"

module Fastlane
  module Actions
    module SharedValues
      XCROSS_SIGNING_STATE_PATH = :XCROSS_SIGNING_STATE_PATH
    end

    # Run locally once: packs the xcross signing identity for CI secrets.
    class XcrossExportSigningStateAction < Action
      def self.run(params)
        h = Helper::XcrossHelper
        src = params[:config_dir] || h.config_dir
        bytes, names = h.export_signing_state(src)
        encoded = Base64.strict_encode64(bytes)
        UI.important("The signing state contains PRIVATE KEYS. Store it only in a masked CI secret.")
        if names.include?("grandslam-session.json") && ENV["XCROSS_SESSION_BINDING"] != "key-only"
          UI.important("An Apple ID session is only portable if it was created with XCROSS_SESSION_BINDING=key-only. " \
                       "Otherwise it is bound to this machine and CI cannot use it; re-run `xcross auth` with that variable set.")
        end
        if params[:output_path]
          path = File.expand_path(params[:output_path])
          File.open(path, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |f| f.write(encoded) }
          Actions.lane_context[SharedValues::XCROSS_SIGNING_STATE_PATH] = path
          UI.success("Wrote base64 signing state (#{names.size} files) to #{path}")
        else
          puts(encoded)
        end
        encoded
      end

      def self.description
        "Export the xcross signing identity as base64 .tar.gz for a CI secret"
      end

      def self.details
        "Packs signing/*/identity and signing/*/distribution/identity (identities only, never profiles) plus grandslam-session.json, local.key and anisette-state.json when present. " \
          "Pass the result to xcross_auth, xcross_flutter_build, xcross_compose_build or xcross_swift_build as signing_state so CI reuses one certificate."
      end

      def self.authors
        ["Artemis Kushner"]
      end

      def self.available_options
        [
          FastlaneCore::ConfigItem.new(key: :output_path, env_name: "XCROSS_SIGNING_STATE_OUTPUT", optional: true,
                                       description: "Write the base64 here (0600) instead of printing it"),
          FastlaneCore::ConfigItem.new(key: :config_dir, env_name: "XCROSS_CONFIG_DIR", optional: true,
                                       description: "xcross config dir (default: %APPDATA%\\xcross or ~/.config/xcross)")
        ]
      end

      def self.output
        [["XCROSS_SIGNING_STATE_PATH", "Path of the written base64 file"]]
      end

      def self.return_value
        "The base64-encoded .tar.gz"
      end

      def self.example_code
        ['xcross_export_signing_state(output_path: "xcross-signing.b64")']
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
