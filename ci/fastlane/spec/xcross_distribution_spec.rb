# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

describe "distribution builds" do
  let(:h) { Fastlane::Helper::XcrossHelper }
  let(:action) { Fastlane::Actions::XcrossFlutterBuildAction }
  let(:sv) { Fastlane::Actions::SharedValues }
  let(:ctx) { Fastlane::Actions.lane_context }
  let(:project) { File.join(ENV["HOME"], "app") }
  let(:ipa) { File.join(project, "build", "xcross-ios", "Runner.ipa") }

  before do
    FileUtils.mkdir_p(File.dirname(ipa))
    File.write(File.join(project, "pubspec.yaml"), "name: app")
    File.write(ipa, "ipa")
  end

  %w[flutter compose swift].each do |framework|
    %w[app-store ad-hoc].each do |method|
      it "builds #{framework} #{method} as a signed ipa without development flags" do
        args = h.build_args({ export_method: method, sign: true, ipa: false }, framework)
        expect(args).to include("--ipa", "--export-method", method)
        expect(args).not_to include("--sign", "-u", "-d")
      end
    end
  end

  it "clears a previous Flutter IPA before an app-only Compose build" do
    stub_xcross(output: "Wrote #{ipa} (signed as old.app)\n")
    action.run(config(action, project_dir: project))
    app = File.join(project, "build", "xcross-ios", "Runner.app")
    FileUtils.mkdir_p(app)
    stub_xcross(output: "Wrote unsigned #{app} (use --sign)\n")
    compose = Fastlane::Actions::XcrossComposeBuildAction
    compose.run(config(compose, project_dir: project, ipa: false))
    expect(ctx[sv::XCROSS_IPA_PATH]).to be_nil
    expect(ctx[sv::IPA_OUTPUT_PATH]).to be_nil
    expect(ctx[sv::XCROSS_SIGNED_BUNDLE_ID]).to be_nil
    expect(ENV["IPA_OUTPUT_PATH"]).to be_nil
    expect(ctx[sv::XCROSS_APP_PATH]).to eq(app)
  end

  it "clears a previous IPA even when validation fails" do
    ctx[sv::XCROSS_IPA_PATH] = ipa
    ctx[sv::IPA_OUTPUT_PATH] = ipa
    expect { action.run(config(action, project_dir: File.join(project, "missing"))) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /does not exist/)
    expect(ctx[sv::XCROSS_IPA_PATH]).to be_nil
    expect(ctx[sv::IPA_OUTPUT_PATH]).to be_nil
  end

  it "keeps development the default and supports explicit development" do
    expect(config(action, {}).fetch(:export_method)).to eq("development")
    expect(h.build_args({ sign: true, udid: "U" }, "flutter")).to include("--sign", "-u", "U")
  end

  %i[udid device_id].each do |key|
    it "rejects #{key} for distribution even when sign is false" do
      expect { h.build_args({ export_method: "app-store", key => "D" }, "flutter") }
        .to raise_error(FastlaneCore::Interface::FastlaneError, /udid\/device_id/)
    end
  end

  it "rejects non-release App Store and simulator distribution" do
    expect { h.build_args({ export_method: "app-store", configuration: "debug" }, "flutter") }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /configuration release/)
    expect { h.build_args({ export_method: "ad-hoc", target_platform: "simulator" }, "compose") }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /iphone/)
  end

  it "accepts ad-hoc debug and iphone" do
    expect(h.build_args({ export_method: "ad-hoc", configuration: "debug", target_platform: "iphone" }, "flutter"))
      .to include("--debug", "--target-platform", "iphone")
  end

  it "reads export_method from XCROSS_EXPORT_METHOD" do
    old = ENV["XCROSS_EXPORT_METHOD"]
    begin
      ENV["XCROSS_EXPORT_METHOD"] = "ad-hoc"
      expect(config(action, {})[:export_method]).to eq("ad-hoc")
    ensure
      old ? ENV["XCROSS_EXPORT_METHOD"] = old : ENV.delete("XCROSS_EXPORT_METHOD")
    end
  end

  it "rejects invalid export methods" do
    expect { config(action, export_method: "enterprise") }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /export_method/)
  end

  it "warns about the certificate quota and sets lane context and IPA_OUTPUT_PATH" do
    stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
    expect(FastlaneCore::UI).to receive(:important).with(/NEW Apple Distribution certificate.*never revokes/)
    action.run(config(action, project_dir: project, export_method: "app-store", ipa: false))
    expect(ctx[sv::XCROSS_EXPORT_METHOD]).to eq("app-store")
    expect(ctx[sv::IPA_OUTPUT_PATH]).to eq(ipa)
  end

  it "does not warn when the distribution identity is restored before the build" do
    state = Base64.strict_encode64(tar_gz([
      ["signing/T/distribution/identity/cert.pem", :file, "cert"],
      ["signing/T/distribution/identity/key.pem", :file, "key"]
    ]))
    stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
    expect(FastlaneCore::UI).not_to receive(:important)
    action.run(config(action, project_dir: project, export_method: "app-store", signing_state: state))
  end

  it "auto-authenticates with the lane API key even without sign: true" do
    ctx[sv::APP_STORE_CONNECT_API_KEY] = { key_id: "K", issuer_id: "I", key: PEM }
    calls = stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
    expect(FastlaneCore::UI).not_to receive(:important).with(/development certificate/)
    action.run(config(action, project_dir: project, export_method: "app-store"))
    expect(calls.map { |c| c[:argv][1] }).to eq(%w[auth flutter])
  end

  it "finds an ipa fallback for distribution even when ipa was false" do
    stub_xcross(output: "done\n")
    expect(action.run(config(action, project_dir: project, export_method: "app-store", ipa: false))).to eq(ipa)
  end
end

describe Fastlane::Actions::XcrossExportSigningStateAction do
  it "packs both identities but never distribution profiles" do
    h = Fastlane::Helper::XcrossHelper
    src = h.config_dir
    %w[identity/key.pem distribution/identity/key.pem distribution/identity/cert.pem distribution/profiles/app-store/1.mobileprovision].each do |rel|
      path = File.join(src, "signing", "T", rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, rel)
    end
    bytes, names = h.export_signing_state(src)
    expect(names).to eq(%w[signing/T/distribution/identity/cert.pem signing/T/distribution/identity/key.pem signing/T/identity/key.pem])
    expect(h.restore_signing_state(Base64.strict_encode64(bytes), File.join(ENV["HOME"], "restored"))).to eq(names)
  end

  it "can export a distribution-only identity" do
    h = Fastlane::Helper::XcrossHelper
    path = File.join(h.config_dir, "signing", "T", "distribution", "identity", "cert.pem")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "cert")
    expect(h.export_signing_state(h.config_dir).last).to eq(["signing/T/distribution/identity/cert.pem"])
  end
end

describe Fastlane::Actions::XcrossUploadAction do
  let(:h) { Fastlane::Helper::XcrossHelper }
  let(:ctx) { Fastlane::Actions.lane_context }
  let(:sv) { Fastlane::Actions::SharedValues }
  let(:ipa) { File.join(ENV["HOME"], "Runner.ipa") }

  before { File.write(ipa, "ipa") }

  it "uses the build ipa by default, waits for 30 minutes and records the upload id" do
    ctx[sv::XCROSS_IPA_PATH] = ipa
    calls = stub_xcross(output: "ℹ Upload id    UP-123\n")
    expect(described_class.run(config(described_class, {}))).to eq("UP-123")
    expect(calls.first[:argv]).to eq(["xcross", "upload", ipa, "--timeout", "30"])
    expect(ctx[sv::XCROSS_UPLOAD_ID]).to eq("UP-123")
  end

  it "falls back to IPA_OUTPUT_PATH" do
    ctx[sv::IPA_OUTPUT_PATH] = ipa
    calls = stub_xcross
    described_class.run(config(described_class, {}))
    expect(calls.first[:argv][2]).to eq(ipa)
  end

  it "uploads the IPA published by a Compose app-store build" do
    compose = Fastlane::Actions::XcrossComposeBuildAction
    calls = stub_xcross(output: "Wrote #{ipa}\n")
    compose.run(config(compose, project_dir: ENV["HOME"], export_method: "app-store"))
    expect(calls.first[:argv]).to eq(%w[xcross compose build --configuration release --ipa --export-method app-store])

    calls = stub_xcross(output: "Upload id UP1\n")
    expect(described_class.run(config(described_class, {}))).to eq("UP1")
    expect(calls.first[:argv]).to eq(["xcross", "upload", ipa, "--timeout", "30"])
  end

  it "uploads the IPA published by a Swift app-store build" do
    swift = Fastlane::Actions::XcrossSwiftBuildAction
    calls = stub_xcross(output: "Wrote #{ipa}\n")
    swift.run(config(swift, project_dir: ENV["HOME"], project: "App.xcodeproj", scheme: "App", export_method: "app-store"))
    expect(calls.first[:argv]).to eq(%w[xcross swift build --configuration release --project App.xcodeproj --scheme App --ipa --export-method app-store])

    calls = stub_xcross(output: "Upload id UP2\n")
    expect(described_class.run(config(described_class, {}))).to eq("UP2")
    expect(calls.first[:argv]).to eq(["xcross", "upload", ipa, "--timeout", "30"])
  end

  it "passes all options with the CLI spellings" do
    calls = stub_xcross
    described_class.run(config(described_class, ipa: ipa, app_id: 123, wait: false, timeout: 12, dry_run: true))
    expect(calls.first[:argv]).to eq(["xcross", "upload", ipa, "--app-id", "123", "--no-wait", "--timeout", "12", "--dry-run"])
  end

  it "authenticates from the lane key when not signed in, without a development warning" do
    ctx[sv::APP_STORE_CONNECT_API_KEY] = { key_id: "K", issuer_id: "I", key: PEM }
    calls = stub_xcross(output: "Upload id UP1\n")
    expect(FastlaneCore::UI).not_to receive(:important)
    described_class.run(config(described_class, ipa: ipa))
    expect(calls.map { |c| c[:argv][1] }).to eq(%w[auth upload])
  end

  it "does not sign in again when already authenticated" do
    h.record_auth("K", "/key")
    ctx[sv::APP_STORE_CONNECT_API_KEY] = { key_id: "K", issuer_id: "I", key: PEM }
    calls = stub_xcross
    described_class.run(config(described_class, ipa: ipa))
    expect(calls.map { |c| c[:argv][1] }).to eq(["upload"])
  end

  it "honors explicitly passed authentication" do
    calls = stub_xcross
    described_class.run(config(described_class, ipa: ipa, api_key: { key_id: "K", issuer_id: "I", key: PEM }))
    expect(calls.map { |c| c[:argv][1] }).to eq(%w[auth upload])
  end

  it "fails the lane on a non-zero upload exit" do
    stub_xcross(code: 1)
    expect { described_class.run(config(described_class, ipa: ipa)) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /exit code 1/)
  end

  it "rejects missing input and invalid timeout before calling xcross" do
    expect(h).not_to receive(:run)
    expect { described_class.run(config(described_class, {})) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /No .ipa/)
    expect { described_class.run(config(described_class, ipa: ipa, timeout: 0)) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /timeout/)
  end

  it "reads app_id from XCROSS_APP_STORE_APP_ID" do
    old = ENV["XCROSS_APP_STORE_APP_ID"]
    begin
      ENV["XCROSS_APP_STORE_APP_ID"] = "987654321"
      calls = stub_xcross
      described_class.run(config(described_class, ipa: ipa))
      expect(calls.first[:argv]).to include("--app-id", "987654321")
    ensure
      old ? ENV["XCROSS_APP_STORE_APP_ID"] = old : ENV.delete("XCROSS_APP_STORE_APP_ID")
    end
  end

  it "clears a stale upload id on a dry run" do
    ctx[sv::XCROSS_UPLOAD_ID] = "old-id"
    stub_xcross(output: "Dry run: would upload 1 (2) to app 1\n")
    expect(described_class.run(config(described_class, ipa: ipa, dry_run: true))).to be_nil
    expect(ctx[sv::XCROSS_UPLOAD_ID]).to be_nil
  end

  it "parses ANSI output without capturing secret URLs or trailing text" do
    expect(h.parse_upload_id("\e[32mℹ Upload id UP1\e[0m\nUploading\n")).to eq("UP1")
  end
end
