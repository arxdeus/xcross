# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

require "fastlane/action"
require_relative "../helper/xcross_helper"

module Fastlane
  module Actions
    # Removes everything xcross_auth left on the runner.
    class XcrossCleanupAction < Action
      def self.run(params)
        h = Helper::XcrossHelper
        UI.message("xcross_auth did not run in this job, cleaning anyway") unless h.signed_in?
        removed = h.cleanup(params)
        UI.success("xcross credentials cleaned (#{removed.size} files removed)")
        removed
      end

      def self.description
        "Run `xcross auth clean` and delete the .p8 keys and scratch state written by the xcross actions"
      end

      def self.details
        "Use it in after_all and error blocks on shared or persistent runners. A missing xcross binary is not an error."
      end

      def self.authors
        ["Artemis Kushner"]
      end

      def self.available_options
        [
          FastlaneCore::ConfigItem.new(key: :xcross_path, env_name: "XCROSS_PATH", optional: true,
                                       description: "xcross binary (default: xcross on PATH)")
        ]
      end

      def self.return_value
        "Array of removed file paths"
      end

      def self.example_code
        ["after_all { |_lane| xcross_cleanup }\nerror { |_lane, _e| xcross_cleanup }"]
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
