# SPDX-License-Identifier: AGPL-3.0-only
# Manual E2E only. spec_helper would hide the restored SDK under a temporary HOME.
require "fastlane"
require "fastlane/plugin/xcross"

Fastlane.load_actions
project = File.expand_path("../../../examples/flutter_example", __dir__)
action = Fastlane::Actions::XcrossFlutterBuildAction
params = FastlaneCore::Configuration.create(action.available_options,
                                            project_dir: project, configuration: "release", ipa: true, sign: false)
ipa = action.run(params)
ctx = Fastlane::Actions.lane_context
abort "Expected unsigned IPA" unless ctx[:XCROSS_SIGNED_BUNDLE_ID].nil? && ctx[:IPA_OUTPUT_PATH] == ipa && File.file?(ipa)
entries = IO.popen(["unzip", "-Z1", ipa], &:readlines)
abort "Invalid Flutter IPA" unless $?.success? && entries.any? { |entry| entry.match?(%r{^Payload/[^/]+\.app/Frameworks/Flutter\.framework/Flutter$}) }
