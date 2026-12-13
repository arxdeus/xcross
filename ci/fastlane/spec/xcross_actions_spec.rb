# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

describe "Fastlane build actions" do
  let(:flutter) { Fastlane::Actions::XcrossFlutterBuildAction }
  let(:compose) { Fastlane::Actions::XcrossComposeBuildAction }
  let(:swift) { Fastlane::Actions::XcrossSwiftBuildAction }

  it "exposes only the selected framework's options and no framework selector" do
    flutter_keys = flutter.available_options.map(&:key)
    compose_keys = compose.available_options.map(&:key)
    swift_keys = swift.available_options.map(&:key)
    expect(flutter_keys - compose_keys).to contain_exactly(:target, :flavor, :build_name, :build_number,
                                                          :dart_defines, :dart_define_from_file, :split_debug_info,
                                                          :obfuscate, :tree_shake_icons, :pub)
    expect(compose_keys - flutter_keys).to contain_exactly(:bundle_id, :app_name, :entry, :ios_app_dir)
    expect(swift_keys - flutter_keys).to contain_exactly(:project, :scheme, :product, :bundle_id, :app_name)
    expect(swift_keys - compose_keys).to contain_exactly(:project, :scheme, :product)
    expect(compose_keys - swift_keys).to contain_exactly(:entry, :ios_app_dir)
    expect(flutter_keys | compose_keys | swift_keys).not_to include(:framework)
  end

  it "rejects options from the other framework before running xcross" do
    err = FastlaneCore::Interface::FastlaneError
    expect { config(flutter, bundle_id: "com.example.app") }.to raise_error(err, /option 'bundle_id'/)
    expect { config(compose, build_number: 1) }.to raise_error(err, /option 'build_number'/)
    expect { config(compose, scheme: "App") }.to raise_error(err, /option 'scheme'/)
    expect { config(swift, build_number: 1) }.to raise_error(err, /option 'build_number'/)
    expect { config(swift, entry: "swift") }.to raise_error(err, /option 'entry'/)
  end
end

describe Fastlane::Actions::XcrossFlutterBuildAction do
  let(:project) { File.join(ENV["HOME"], "app") }
  let(:out_dir) { File.join(project, "build", "xcross-ios") }
  let(:ctx) { Fastlane::Actions.lane_context }
  let(:sv) { Fastlane::Actions::SharedValues }

  before do
    FileUtils.mkdir_p(out_dir)
    File.write(File.join(project, "settings.gradle.kts"), "")
  end

  it "runs flutter build in the project dir and sets lane context" do
    ipa = File.join(out_dir, "Runner.ipa")
    File.write(ipa, "x")
    FileUtils.mkdir_p(File.join(out_dir, "Runner.app.dSYM"))
    calls = stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa (signed as com.ex.app)\n")
    result = described_class.run(config(described_class, project_dir: project, sign: true, udid: "U1", bundle_id_mode: "prefixed"))

    expect(result).to eq(ipa)
    expect(calls.first[:argv]).to eq(%w[xcross flutter build --release --ipa --export-method development --sign -u U1])
    expect(calls.first[:opts][:chdir]).to eq(project)
    expect(calls.first[:env]).to include("XCROSS_BUNDLE_ID" => "prefixed", "NO_COLOR" => "1")
    expect(ctx[sv::IPA_OUTPUT_PATH]).to eq(ipa)
    expect(ctx[sv::XCROSS_IPA_PATH]).to eq(ipa)
    expect(ctx[sv::XCROSS_OUTPUT_PATH]).to eq(ipa)
    expect(ctx[sv::XCROSS_SIGNED_BUNDLE_ID]).to eq("com.ex.app")
    expect(ctx[sv::DSYM_OUTPUT_PATH]).to end_with("Runner.app.dSYM")
  end

  it "falls back to the newest artifact without a Wrote line" do
    app = File.join(out_dir, "Runner.app")
    FileUtils.mkdir_p(app)
    stub_xcross(output: "done\n")
    expect(described_class.run(config(described_class, project_dir: project, ipa: false, configuration: "debug"))).to eq(app)
    expect(ctx[sv::XCROSS_APP_PATH]).to eq(app)
  end

  it "authenticates first and warns without signing_state" do
    File.write(File.join(out_dir, "Runner.ipa"), "x")
    calls = stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
    expect(FastlaneCore::UI).to receive(:important).with(/revokes every development certificate/)
    described_class.run(config(described_class, project_dir: project, api_key: { key_id: "K1", issuer_id: "I1", key: PEM }))
    expect(calls.map { |c| c[:argv][1] }).to eq(%w[auth flutter])
    expect(calls.first[:argv]).to eq(["xcross", "auth", "--issuer-id", "I1", "--key-id", "K1", "--private-key",
                                      File.join(ENV["HOME"], ".xcross-ci", "AuthKey_K1.p8")])
  end

  it "fails when xcross fails" do
    stub_xcross(code: 1)
    expect { described_class.run(config(described_class, project_dir: project)) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /exit code 1/)
  end
end

describe Fastlane::Actions::XcrossComposeBuildAction do
  it "runs compose in the project dir even when a Flutter project is present" do
    project = File.join(ENV["HOME"], "mixed-project")
    app = File.join(project, "build", "xcross-ios-simulator", "Example.app")
    FileUtils.mkdir_p(app)
    File.write(File.join(project, "pubspec.yaml"), "name: app")
    calls = stub_xcross(output: "Wrote #{app}\n")
    result = described_class.run(config(described_class, project_dir: project, configuration: "debug",
                                       ipa: false, target_platform: "simulator", bundle_id: "com.example.app",
                                       app_name: "Example", entry: "swift", ios_app_dir: "iosApp"))

    expect(calls.first[:argv]).to eq(%w[xcross compose build --configuration debug --bundle-id com.example.app
                                       --app-name Example --entry swift --ios-app-dir iosApp --target-platform simulator
                                       --export-method development])
    expect(calls.first[:opts][:chdir]).to eq(project)
    expect(result).to eq(app)
    expect(Fastlane::Actions.lane_context[Fastlane::Actions::SharedValues::XCROSS_APP_PATH]).to eq(app)
  end
end

describe Fastlane::Actions::XcrossSwiftBuildAction do
  let(:ctx) { Fastlane::Actions.lane_context }
  let(:sv) { Fastlane::Actions::SharedValues }

  it "runs swift build in the project dir with Xcode options and simulator fallback" do
    project = File.join(ENV["HOME"], "swift-app")
    app = File.join(project, "build", "xcross-ios", "simulator", "MyApp.app")
    FileUtils.mkdir_p(app)
    File.write(File.join(project, "Package.swift"), "")
    calls = stub_xcross(output: "done\n")
    result = described_class.run(config(described_class, project_dir: project, configuration: "debug",
                                       ipa: false, target_platform: "simulator", project: "App.xcworkspace",
                                       scheme: "App", product: "AppProduct", bundle_id: "com.example.swift",
                                       app_name: "MyApp"))

    expect(calls.first[:argv]).to eq(%w[xcross swift build --configuration debug --project App.xcworkspace
                                       --scheme App --product AppProduct --bundle-id com.example.swift
                                       --app-name MyApp --target-platform simulator --export-method development])
    expect(calls.first[:opts][:chdir]).to eq(project)
    expect(result).to eq(app)
    expect(ctx[sv::XCROSS_APP_PATH]).to eq(app)
  end

  it "builds a signed swift ipa and records lane context" do
    project = File.join(ENV["HOME"], "swift-device")
    out_dir = File.join(project, "build", "xcross-ios")
    ipa = File.join(out_dir, "MyApp.ipa")
    FileUtils.mkdir_p(File.join(out_dir, "MyApp.app.dSYM"))
    File.write(ipa, "x")
    calls = stub_xcross(output: "Wrote build/xcross-ios/MyApp.ipa (signed as com.example.swift)\n")
    result = described_class.run(config(described_class, project_dir: project, sign: true, udid: "U1",
                                       project: "App.xcodeproj", scheme: "App"))

    expect(result).to eq(ipa)
    expect(calls.first[:argv]).to eq(%w[xcross swift build --configuration release --project App.xcodeproj
                                       --scheme App --ipa --export-method development --sign -u U1])
    expect(ctx[sv::IPA_OUTPUT_PATH]).to eq(ipa)
    expect(ctx[sv::XCROSS_IPA_PATH]).to eq(ipa)
    expect(ctx[sv::XCROSS_SIGNED_BUNDLE_ID]).to eq("com.example.swift")
    expect(ctx[sv::DSYM_OUTPUT_PATH]).to end_with("MyApp.app.dSYM")
  end
end

describe Fastlane::Actions::XcrossAuthAction do
  it "restores signing state silently and sets key-only binding" do
    state = Base64.strict_encode64(tar_gz([["signing/T/identity/key.pem", :file, "k"], ["grandslam-session.json", :file, "{}"]]))
    stub_xcross
    expect(FastlaneCore::UI).not_to receive(:important)
    r = described_class.run(config(described_class, signing_state: state, api_key: { key_id: "K", issuer_id: "I", key: PEM }))
    expect(r).to eq(api_key: true, signing_state: true)
    expect(ENV["XCROSS_SESSION_BINDING"]).to eq("key-only")
    expect(File.read(File.join(ENV["XDG_CONFIG_HOME"], "xcross", "signing", "T", "identity", "key.pem"))).to eq("k")
  end

  it "fails with nothing to authenticate" do
    expect { described_class.run(config(described_class, {})) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /Nothing to authenticate/)
  end
end

describe Fastlane::Actions::XcrossExportSigningStateAction do
  it "writes base64 to output_path with 0600" do
    cfg = File.join(ENV["XDG_CONFIG_HOME"], "xcross")
    FileUtils.mkdir_p(File.join(cfg, "signing", "T", "identity"))
    File.write(File.join(cfg, "signing", "T", "identity", "key.pem"), "k")
    out = File.join(ENV["HOME"], "state.b64")
    described_class.run(config(described_class, output_path: out))
    expect(File.stat(out).mode & 0o777).to eq(0o600)
    expect(Fastlane::Helper::XcrossHelper.restore_signing_state(out, File.join(ENV["HOME"], "r")))
      .to eq(["signing/T/identity/key.pem"])
  end
end

describe Fastlane::Actions::XcrossSetupAction do
  it "verifies a preinstalled xcross" do
    calls = stub_xcross(output: "xcross 2.2.0\n")
    expect(described_class.run(config(described_class, version: "preinstalled", xcross_path: "/x/xcross"))).to eq("xcross 2.2.0")
    expect(calls.first[:argv]).to eq(%w[/x/xcross --version])
  end

  it "runs host setup and skips an installed SDK" do
    sdk = File.join(ENV["XDG_CONFIG_HOME"], "xcross", "swift-sdks", "xcross-darwin.artifactbundle")
    FileUtils.mkdir_p(sdk)
    File.write(File.join(sdk, "info.json"), "{}")
    calls = stub_xcross(output: "xcross 2.2.0\n")
    described_class.run(config(described_class, version: "preinstalled", host_setup: true, swift_version: "skip", xcode_xip: "/nope.xip"))
    expect(calls.map { |c| c[:argv][1..-1] }).to eq([["--version"], %w[setup --yes]])
  end

  it "rejects a non-xip file and installs a real one" do
    xip = File.join(ENV["HOME"], "Xcode.xip")
    File.write(xip, "PK..")
    stub_xcross(output: "xcross 2.2.0\n")
    expect { described_class.run(config(described_class, version: "preinstalled", xcode_xip: xip)) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /xar!/)
    File.write(xip, "xar!rest")
    calls = stub_xcross(output: "xcross 2.2.0\n")
    described_class.run(config(described_class, version: "preinstalled", xcode_xip: xip))
    expect(calls.last[:argv]).to eq(["xcross", "sdk", "install", xip])
  end

  it "downloads, verifies and extracts a release asset" do
    h = Fastlane::Helper::XcrossHelper
    allow(h).to receive(:host_os).and_return("linux")
    allow(h).to receive(:host_arch).and_return("x64")
    payload = tar_gz([["bin/xcross", :file, "#!/bin/sh\n"]])
    urls = []
    allow(h).to receive(:download) do |url, dest|
      urls << url
      File.binwrite(dest, url.end_with?(".sha256") ? "#{Digest::SHA256.hexdigest(payload)} *xcross-linux-x64.tar.gz\n" : payload)
      dest
    end
    real = Open3.method(:popen2e)
    calls = []
    allow(Open3).to receive(:popen2e) do |*args, **opts, &blk|
      if args[1] == "tar"
        real.call(*args, **opts, &blk)
      else
        calls << args[1..-1]
        blk.call(StringIO.new, StringIO.new("xcross 2.2.0\n"), double(value: XcrossSpecHelpers::FakeStatus.new(0)))
      end
    end
    dir = File.join(ENV["HOME"], "inst")
    described_class.run(config(described_class, version: "2.2.0", install_dir: dir, swift_version: "skip"))
    expect(urls).to eq(%w[https://github.com/arxdeus/xcross/releases/download/v2.2.0/xcross-linux-x64.tar.gz
                          https://github.com/arxdeus/xcross/releases/download/v2.2.0/xcross-linux-x64.tar.gz.sha256])
    expect(File.exist?(File.join(dir, "bin", "xcross"))).to be(true)
    expect(ENV["PATH"].split(File::PATH_SEPARATOR).first).to eq(File.join(dir, "bin"))
    expect(calls).to eq([[File.join(dir, "bin", "xcross"), "--version"]])
  end

  it "fails on a checksum mismatch" do
    h = Fastlane::Helper::XcrossHelper
    allow(h).to receive(:host_os).and_return("linux")
    allow(h).to receive(:download) { |url, dest| File.binwrite(dest, url.end_with?(".sha256") ? "#{'0' * 64} *a\n" : "x") }
    expect { described_class.run(config(described_class, install_dir: File.join(ENV["HOME"], "i"))) }
      .to raise_error(FastlaneCore::Interface::FastlaneError, /mismatch/)
  end
end
