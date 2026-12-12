# SPDX-License-Identifier: AGPL-3.0-only
# Test actual process execution and artifact discovery without downloading an SDK.
describe "Unsigned build subprocess" do
  [Fastlane::Actions::XcrossFlutterBuildAction, Fastlane::Actions::XcrossComposeBuildAction].each do |action|
    it "passes unsigned arguments and captures the IPA for #{action}" do
      project = File.join(ENV.fetch("HOME"), "sample app")
      Dir.mkdir(project)
      bin = File.join(project, "fixture cli")
      File.write(bin, <<~'SH')
        #!/bin/sh
        set -eu
        printf '%s\n' "$@" > arguments
        mkdir -p build/xcross-ios
        echo fixture > build/xcross-ios/Example.ipa
        echo 'Wrote build/xcross-ios/Example.ipa' >&2
      SH
      File.chmod(0o700, bin)
      ipa = action.run(config(action, project_dir: project, xcross_path: bin, sign: false, ipa: true))
      expected = action == Fastlane::Actions::XcrossFlutterBuildAction ? %w[flutter build --release] : %w[compose build --configuration release]
      expect(File.readlines(File.join(project, "arguments"), chomp: true)).to eq(expected + %w[--ipa --export-method development])
      expect(ipa).to eq(File.join(project, "build/xcross-ios/Example.ipa"))
      expect(Fastlane::Actions.lane_context[:IPA_OUTPUT_PATH]).to eq(ipa)
      expect(Fastlane::Actions.lane_context[:XCROSS_SIGNED_BUNDLE_ID]).to be_nil
    end
  end
end
