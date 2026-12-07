# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

describe "xcross follow-ups" do
  let(:h) { Fastlane::Helper::XcrossHelper }
  let(:err) { FastlaneCore::Interface::FastlaneError }
  let(:ci) { File.join(ENV["HOME"], ".xcross-ci") }

  describe "xcross_cleanup" do
    it "runs auth clean and removes keys and state recorded by xcross_auth" do
      calls = stub_xcross
      Fastlane::Actions::XcrossAuthAction.run(config(Fastlane::Actions::XcrossAuthAction, api_key: { key_id: "K1", issuer_id: "I", key: PEM }))
      expect(h.signed_in?).to be(true)
      File.write(h.setup_config_path, "x")
      removed = Fastlane::Actions::XcrossCleanupAction.run(config(Fastlane::Actions::XcrossCleanupAction, {}))
      expect(calls.last[:argv]).to eq(%w[xcross auth clean])
      expect(removed.map { |p| File.basename(p) }).to contain_exactly("AuthKey_K1.p8", "auth-state.json", "setup-config.yaml")
      expect(Dir.glob(File.join(ci, "*"))).to be_empty
    end

    it "ignores a missing xcross" do
      allow(Open3).to receive(:popen2e).and_raise(Errno::ENOENT)
      FileUtils.mkdir_p(ci)
      File.write(File.join(ci, "AuthKey_X.p8"), "k")
      expect(Fastlane::Actions::XcrossCleanupAction.run(config(Fastlane::Actions::XcrossCleanupAction, {})).size).to eq(1)
    end
  end

  describe "host setup" do
    it "parses toolchains.llvm in all three forms" do
      expect(h.parse_llvm_dirs("toolchains:\n  llvm:\n    - /a\n    - \"/b c\"\n  swift: /s\nother: 1\n")).to eq(["/a", "/b c"])
      expect(h.parse_llvm_dirs("toolchains:\n  llvm: [/a, '/b']\n")).to eq(%w[/a /b])
      expect(h.parse_llvm_dirs("toolchains:\n  llvm: /a\n")).to eq(["/a"])
      expect(h.parse_llvm_dirs("llvm: /nope\n")).to eq([])
    end

    it "runs setup with a freshly seeded scratch XCROSS_CONFIG and prepends recorded dirs" do
      FileUtils.mkdir_p(ci)
      File.write(h.setup_config_path, "stale")
      FileUtils.mkdir_p(File.join(ENV["HOME"], ".local", "bin"))
      seen = nil
      allow(Open3).to receive(:popen2e) do |env, *argv, **_o, &blk|
        seen = [env, argv, File.exist?(h.setup_config_path) && File.read(h.setup_config_path)]
        File.write(env["XCROSS_CONFIG"], "toolchains:\n  llvm:\n    - /opt/llvm/bin\n") if argv[1] == "setup"
        blk.call(StringIO.new, StringIO.new("xcross 2.2.0\n"), double(value: XcrossSpecHelpers::FakeStatus.new(0)))
      end
      Fastlane::Actions::XcrossSetupAction.run(config(Fastlane::Actions::XcrossSetupAction, version: "preinstalled", host_setup: true, swift_version: "skip"))
      expect(seen[0]["XCROSS_CONFIG"]).to eq(h.setup_config_path)
      expect(seen[1]).to eq(%w[xcross setup --yes])
      # xcross only records into an existing config: an empty mapping, never
      # the stale content of a previous run.
      expect(seen[2]).to eq("{}\n")
      expect(ENV["PATH"].split(File::PATH_SEPARATOR).first(2)).to eq(["/opt/llvm/bin", File.join(ENV["HOME"], ".local", "bin")])
    end
  end

  describe "swift" do
    it "maps os-release to swift.org platforms" do
      expect(h.swift_platform("ID=ubuntu\nVERSION_ID=\"24.04\"\n", "x64")).to eq(%w[ubuntu2404 ubuntu24.04])
      expect(h.swift_platform("ID=ubuntu\nVERSION_ID=\"26.04\"\n", "arm64")).to eq(%w[ubuntu2404-aarch64 ubuntu24.04-aarch64])
      expect(h.swift_platform("ID=ubuntu\nVERSION_ID=\"22.04\"\n", "x64")).to eq(%w[ubuntu2204 ubuntu22.04])
      expect(h.swift_platform("ID=debian\nVERSION_ID=\"13\"\n", "x64")).to eq(%w[debian12 debian12])
      expect(h.swift_platform("ID=fedora\nVERSION_ID=41\n", "x64")).to eq(%w[fedora39 fedora39])
      expect(h.swift_platform("ID=\"rocky\"\nVERSION_ID=\"9.4\"\n", "x64")).to eq(%w[ubi9 ubi9])
      expect(h.swift_platform("ID=\"amzn\"\nVERSION_ID=\"2\"\n", "x64")).to eq(%w[amazonlinux2 amazonlinux2])
      expect(h.swift_platform("ID=ubuntu\nVERSION_ID=\"20.04\"\n", "x64")).to be_nil
      expect(h.swift_platform("ID=arch\n", "x64")).to be_nil
    end

    it "builds the download url and release tag" do
      expect(h.swift_url("6.4.0", "ubuntu2404", "ubuntu24.04"))
        .to eq("https://download.swift.org/swift-6.4.0-release/ubuntu2404/swift-6.4.0-RELEASE/swift-6.4.0-RELEASE-ubuntu24.04.tar.gz")
      expect(h.swift_release_tag("6.4.0")).to eq("swift-6.4-RELEASE")
      expect(h.swift_release_tag("6.4.1")).to eq("swift-6.4.1-RELEASE")
    end

    it "skips when swift matches, on macOS and when disabled; exports the version on Windows" do
      allow(h).to receive(:host_os).and_return("linux")
      allow(Open3).to receive(:capture2e).with("swift", "--version").and_return(["Swift version 6.4 (swift-6.4-RELEASE)\n", nil])
      expect(h).not_to receive(:download)
      h.ensure_swift("6.4.0")
      h.ensure_swift("skip")
      allow(h).to receive(:host_os).and_return("windows")
      h.ensure_swift("6.4.0")
      expect(ENV["XCROSS_SWIFT_VERSION"]).to eq("6.4.0")
      ENV.delete("XCROSS_SWIFT_VERSION")
    end

    it "downloads, gpg-verifies and extracts on Linux" do
      allow(h).to receive(:host_os).and_return("linux")
      allow(h).to receive(:host_arch).and_return("arm64")
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with("/etc/os-release").and_return(true)
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with("/etc/os-release").and_return("ID=debian\nVERSION_ID=\"12\"\n")
      allow(Open3).to receive(:capture2e).and_return(["Swift version 5.10\n", nil])
      urls = []
      allow(h).to receive(:download) { |u, d| urls << u; File.write(d, "x") }
      calls = stub_xcross
      h.ensure_swift("6.4.0")
      base = "https://download.swift.org/swift-6.4.0-release/debian12-aarch64/swift-6.4.0-RELEASE/swift-6.4.0-RELEASE-debian12-aarch64.tar.gz"
      expect(urls).to eq([base, "#{base}.sig", "https://www.swift.org/keys/all-keys.asc"])
      expect(calls.map { |c| c[:argv][0..1] }).to eq([%w[gpg --batch], %w[gpg --batch], ["tar", "-xzf"]])
      expect(calls[1][:argv]).to include("--verify")
      expect(calls[0][:env]["GNUPGHOME"]).to eq(calls[1][:env]["GNUPGHOME"])
      expect(calls[2][:argv]).to include("--strip-components=1", File.join(ci, "swift-6.4.0"))
      expect(ENV["PATH"].split(File::PATH_SEPARATOR).first).to eq(File.join(ci, "swift-6.4.0", "usr", "bin"))
    end

    it "fails for unsupported distributions" do
      allow(h).to receive(:host_os).and_return("linux")
      allow(Open3).to receive(:capture2e).and_return(["", nil])
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with("/etc/os-release").and_return(true)
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with("/etc/os-release").and_return("ID=arch\n")
      expect { h.ensure_swift("6.4.0") }.to raise_error(err, /skip/)
    end
  end

  describe ".normalize_version" do
    it "normalises tags and resolves majors" do
      expect(h.normalize_version("2.2.0")).to eq("v2.2.0")
      expect(h.normalize_version("v2.2.0")).to eq("v2.2.0")
      expect(h.normalize_version(nil)).to eq("latest")
      expect(h.normalize_version("preinstalled")).to eq("preinstalled")
      body = JSON.dump([{ tag_name: "v3.0.0" }, { tag_name: "v2.3.0-rc1" }, { tag_name: "v2.2.1" }, { tag_name: "v2.2.0" }])
      expect(h).to receive(:github_get).with("https://api.github.com/repos/arxdeus/xcross/releases?per_page=100").twice.and_return(body)
      expect(h.normalize_version("v2")).to eq("v2.2.1")
      expect(h.normalize_version("2")).to eq("v2.2.1")
    end

    it "fails when no release matches and sends a bearer token" do
      allow(h).to receive(:github_get).and_return("[]")
      expect { h.normalize_version("9") }.to raise_error(err, /v9/)
    end

    it "sends GH_TOKEN as bearer" do
      ENV["GH_TOKEN"] = "tok"
      req = nil
      http = double
      allow(http).to receive(:request) { |r| req = r; Net::HTTPOK.new("1.1", "200", "OK").tap { |res| allow(res).to receive(:body).and_return("[]") } }
      allow(Net::HTTP).to receive(:start).and_yield(http)
      h.github_get("https://api.github.com/x")
      expect(req["Authorization"]).to eq("Bearer tok")
    ensure
      ENV.delete("GH_TOKEN")
    end
  end

  describe "xcross_build" do
    let(:project) { File.join(ENV["HOME"], "app") }

    before do
      FileUtils.mkdir_p(File.join(project, "build", "xcross-ios"))
      File.write(File.join(project, "pubspec.yaml"), "")
      File.write(File.join(project, "build", "xcross-ios", "Runner.ipa"), "x")
    end

    it "signs in with the lane context API key when signing" do
      Fastlane::Actions.lane_context[Fastlane::Actions::SharedValues::APP_STORE_CONNECT_API_KEY] = { key_id: "K7", issuer_id: "I", key: PEM }
      calls = stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
      Fastlane::Actions::XcrossBuildAction.run(config(Fastlane::Actions::XcrossBuildAction, project_dir: project, sign: true, udid: "U"))
      expect(calls.map { |c| c[:argv][1] }).to eq(%w[auth flutter])
    end

    it "does not sign in for unsigned builds" do
      Fastlane::Actions.lane_context[Fastlane::Actions::SharedValues::APP_STORE_CONNECT_API_KEY] = { key_id: "K7", issuer_id: "I", key: PEM }
      calls = stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
      Fastlane::Actions::XcrossBuildAction.run(config(Fastlane::Actions::XcrossBuildAction, project_dir: project))
      expect(calls.map { |c| c[:argv][1] }).to eq(%w[flutter])
    end

    it "redacts dart-define values in the echoed command only" do
      calls = stub_xcross(output: "Wrote build/xcross-ios/Runner.ipa\n")
      expect(FastlaneCore::UI).to receive(:command).with(satisfy { |c| c.include?("--dart-define API_KEY=***") && !c.include?("s3cret") })
      Fastlane::Actions::XcrossBuildAction.run(config(Fastlane::Actions::XcrossBuildAction, project_dir: project, dart_defines: { "API_KEY" => "s3cret" }))
      expect(calls.first[:argv]).to include("API_KEY=s3cret")
    end
  end
end
