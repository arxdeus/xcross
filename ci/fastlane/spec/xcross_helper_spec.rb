# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

describe Fastlane::Helper::XcrossHelper do
  let(:h) { described_class }
  let(:err) { FastlaneCore::Interface::FastlaneError }

  describe ".build_args" do
    it "builds a flutter release ipa command" do
      args = h.build_args({ configuration: "release", ipa: true, flavor: "staging", target: "lib/main_staging.dart",
                            build_name: "1.2.0", build_number: 42, dart_defines: { "API" => "x", "B" => 1 },
                            dart_define_from_file: ["env.json"], split_debug_info: "syms", obfuscate: true,
                            tree_shake_icons: false, pub: false, verbose: true, extra_args: ["--foo"] }, "flutter")
      expect(args).to eq(%w[xcross --verbose flutter build --release --target lib/main_staging.dart --flavor staging
                            --build-name 1.2.0 --build-number 42 --dart-define API=x --dart-define B=1
                            --dart-define-from-file env.json --split-debug-info syms --obfuscate
                            --no-tree-shake-icons --no-pub --ipa --export-method development --foo])
    end

    it "accepts dart_defines as an array" do
      expect(h.build_args({ configuration: "debug", dart_defines: ["A=1"] }, "flutter"))
        .to eq(%w[xcross flutter build --debug --dart-define A=1 --export-method development])
    end

    it "builds a signed compose command" do
      args = h.build_args({ configuration: "release", ipa: true, sign: true, udid: "0000-1", bundle_id: "com.x",
                            app_name: "X", entry: "swift", ios_app_dir: "iosApp", target_platform: "iphone",
                            xcross_path: "/opt/xcross" }, "compose")
      expect(args).to eq(%w[/opt/xcross compose build --configuration release --bundle-id com.x --app-name X
                            --entry swift --ios-app-dir iosApp --ipa --target-platform iphone --export-method development --sign -u 0000-1])
    end

    it "builds a swift command with project, scheme, product, bundle_id and app_name" do
      args = h.build_args({ configuration: "debug", ipa: false, sign: true, device_id: "iPhone", project: "App.xcodeproj",
                            scheme: "AppScheme", product: "AppProduct", bundle_id: "com.x.swift", app_name: "SwiftApp",
                            target_platform: "iphone", verbose: true, extra_args: ["--extra"] }, "swift")
      expect(args).to eq(%w[xcross --verbose swift build --configuration debug --project App.xcodeproj
                            --scheme AppScheme --product AppProduct --bundle-id com.x.swift --app-name SwiftApp
                            --target-platform iphone --export-method development --sign -d iPhone --extra])
    end

    it "uses XCROSS_PATH from env" do
      ENV["XCROSS_PATH"] = "/env/xcross"
      expect(h.build_args({ configuration: "release" }, "compose").first).to eq("/env/xcross")
    end

    it "validates modes, signing and framework-specific values" do
      expect { h.build_args({ configuration: "profile" }, "compose") }.to raise_error(err, /debug, release/)
      expect { h.build_args({ configuration: "profile" }, "swift") }.to raise_error(err, /debug, release/)
      expect { h.build_args({}, "unknown") }.to raise_error(err, /Unsupported framework/)
      expect { h.build_args({ configuration: "release", sign: true }, "flutter") }.to raise_error(err, /udid/)
      expect { h.build_args({ configuration: "debug", sign: true, udid: "u", target_platform: "simulator" }, "flutter") }
        .to raise_error(err, /simulator/)
      expect { h.build_args({ configuration: "release", obfuscate: true }, "flutter") }.to raise_error(err, /split_debug_info/)
      expect { h.build_args({ entry: "objc" }, "compose") }.to raise_error(err, /entry/)
    end
  end

  describe ".build_env" do
    it "maps env options" do
      expect(h.build_env(bundle_id_mode: "original", app_group: "group.x", offline: true))
        .to eq("XCROSS_BUNDLE_ID" => "original", "XCROSS_APP_GROUP" => "group.x", "XCROSS_OFFLINE" => "1")
      expect { h.build_env(bundle_id_mode: "nope") }.to raise_error(err)
    end
  end

  describe ".parse_output" do
    it "parses an unsigned ipa line" do
      expect(h.parse_output("Building...\nWrote unsigned build/xcross-ios/Runner.ipa (12.3 MB)\n"))
        .to eq(path: "build/xcross-ios/Runner.ipa", signed_bundle_id: nil)
    end

    it "parses the signed-as bundle id and strips ANSI" do
      expect(h.parse_output("\e[32mWrote /p/build/xcross-ios/My App.app (signed as XCR-TEAM.com.ex.app)\e[0m\n"))
        .to eq(path: "/p/build/xcross-ios/My App.app", signed_bundle_id: "XCR-TEAM.com.ex.app")
    end

    it "keeps the last match and handles a trailing size" do
      expect(h.parse_output("Wrote a.framework\nWrote b/Runner.ipa 10 MB\n")[:path]).to eq("b/Runner.ipa")
      expect(h.parse_output("nothing")[:path]).to be_nil
    end
  end

  describe "signing state" do
    it "rejects traversal, absolute paths, unknown entries and links" do
      expect { h.validate_entry!("../etc/passwd", :file) }.to raise_error(err, /escapes/)
      expect { h.validate_entry!("signing/../../x", :file) }.to raise_error(err, /escapes/)
      expect { h.validate_entry!("/etc/passwd", :file) }.to raise_error(err, /absolute/)
      expect { h.validate_entry!("C:/x", :file) }.to raise_error(err, /absolute/)
      expect { h.validate_entry!("config.yaml", :file) }.to raise_error(err, /unexpected/)
      expect { h.validate_entry!("signing/a/identity/key", :symlink) }.to raise_error(err, /symlink/)
      expect { h.validate_entry!("signing/a/identity/key", :hardlink) }.to raise_error(err, /hardlink/)
      expect(h.validate_entry!("./signing/T/identity/cert.der", :file)).to eq("signing/T/identity/cert.der")
      expect(h.validate_entry!("local.key", :file)).to eq("local.key")
    end

    it "extracts nothing when one entry is bad" do
      data = Base64.strict_encode64(tar_gz([["signing/T/identity/key.pem", :file, "k"], ["../evil", :file, "x"]]))
      dest = File.join(ENV["HOME"], "dest")
      expect { h.restore_signing_state(data, dest) }.to raise_error(err)
      expect(File.exist?(File.join(dest, "signing"))).to be(false)
    end

    it "rejects symlink members" do
      data = Base64.strict_encode64(tar_gz([["signing/T/identity/key.pem", :symlink, "/etc/passwd"]]))
      expect { h.restore_signing_state(data, File.join(ENV["HOME"], "d")) }.to raise_error(err, /symlink/)
    end

    it "round-trips export and restore via base64, .tar.gz path and base64 file" do
      src = File.join(ENV["HOME"], "src")
      FileUtils.mkdir_p(File.join(src, "signing", "TEAM", "identity"))
      FileUtils.mkdir_p(File.join(src, "signing", "TEAM", "profiles"))
      File.write(File.join(src, "signing", "TEAM", "identity", "key.pem"), "secret")
      File.write(File.join(src, "signing", "TEAM", "profiles", "p.mobileprovision"), "skip")
      File.write(File.join(src, "local.key"), "lk")
      File.write(File.join(src, "config.yaml"), "skip")
      bytes, names = h.export_signing_state(src)
      expect(names).to contain_exactly("signing/TEAM/identity/key.pem", "local.key")

      tgz = File.join(ENV["HOME"], "s.tar.gz")
      File.binwrite(tgz, bytes)
      b64 = File.join(ENV["HOME"], "s.b64")
      File.write(b64, Base64.strict_encode64(bytes))
      [Base64.encode64(bytes), tgz, b64].each_with_index do |input, i|
        dest = File.join(ENV["HOME"], "dest#{i}")
        expect(h.restore_signing_state(input, dest)).to include("local.key")
        expect(File.read(File.join(dest, "signing", "TEAM", "identity", "key.pem"))).to eq("secret")
        expect(File.stat(File.join(dest, "local.key")).mode & 0o777).to eq(0o600)
      end
    end

    it "fails export without an identity and rejects garbage input" do
      expect { h.export_signing_state(ENV["HOME"]) }.to raise_error(err, /No signing identity/)
      expect { h.restore_signing_state("not base64 !!", ENV["HOME"]) }.to raise_error(err, /tar.gz/)
    end
  end

  describe ".resolve_api_key" do
    it "reads a fastlane hash with string keys and base64 content" do
      key = h.resolve_api_key(api_key: { "key_id" => "ABC123", "issuer_id" => "iss",
                                         "key" => Base64.strict_encode64(PEM), "is_key_content_base64" => true })
      expect(key).to eq(key_id: "ABC123", issuer_id: "iss", key: PEM)
    end

    it "reads api_key_path JSON and key_filepath" do
      path = File.join(ENV["HOME"], "k.json")
      File.write(path, JSON.dump(key_id: "K1", issuer_id: "I", key: PEM))
      expect(h.resolve_api_key(api_key_path: path)[:key_id]).to eq("K1")
      p8 = File.join(ENV["HOME"], "AuthKey.p8")
      File.write(p8, PEM)
      expect(h.resolve_api_key(key_id: "K2", issuer_id: "I", key_filepath: p8)[:key]).to eq(PEM)
    end

    it "falls back to the lane context key, else nil" do
      ctx = { Fastlane::Actions::SharedValues::APP_STORE_CONNECT_API_KEY => { key_id: "K3", issuer_id: "I", key: PEM } }
      expect(h.resolve_api_key({}, ctx)[:key_id]).to eq("K3")
      expect(h.resolve_api_key({}, {})).to be_nil
    end

    it "rejects missing fields and non-PEM content" do
      expect { h.resolve_api_key(api_key: { key_id: "K", key: PEM }) }.to raise_error(err, /issuer_id/)
      expect { h.resolve_api_key(api_key: { key_id: "K", issuer_id: "I", key: "nope" }) }.to raise_error(err, /PEM/)
    end

    it "writes the p8 with 0600 under ~/.xcross-ci" do
      path = h.write_p8("K9", PEM)
      expect(path).to eq(File.join(ENV["HOME"], ".xcross-ci", "AuthKey_K9.p8"))
      expect(File.stat(path).mode & 0o777).to eq(0o600)
    end
  end

  describe "setup helpers" do
    it "names assets and urls" do
      expect(h.asset_name("linux", "x64")).to eq("xcross-linux-x64.tar.gz")
      expect(h.asset_name("windows", "arm64")).to eq("xcross-windows-arm64.zip")
      expect { h.asset_name("macos", "arm64") }.to raise_error(err, /install.sh --local/)
      expect(h.asset_url("latest", "a.tar.gz")).to eq("https://github.com/arxdeus/xcross/releases/latest/download/a.tar.gz")
      expect(h.asset_url("v2.2.0", "a.tar.gz")).to eq("https://github.com/arxdeus/xcross/releases/download/v2.2.0/a.tar.gz")
    end

    it "parses and verifies sha256" do
      f = File.join(ENV["HOME"], "a")
      File.write(f, "abc")
      sum = Digest::SHA256.hexdigest("abc")
      expect(h.parse_sha256("#{sum} *a\n")).to eq(sum)
      expect(h.verify_sha256!(f, sum)).to eq(sum)
      expect { h.verify_sha256!(f, "0" * 64) }.to raise_error(err, /mismatch/)
      expect { h.parse_sha256("zz") }.to raise_error(err)
    end
  end

  describe ".run" do
    it "masks redacted values and explains exit code 64" do
      calls = stub_xcross(code: 64)
      expect(FastlaneCore::UI).to receive(:command).with("xcross auth --issuer-id ********")
      expect { h.run(%w[xcross auth --issuer-id secret], redact: ["secret"]) }.to raise_error(err, /usage error/)
      expect(calls.first[:env]).to include("NO_COLOR" => "1")
    end
  end
end
