# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "fastlane/plugin/xcross/version"

Gem::Specification.new do |spec|
  spec.name          = "fastlane-plugin-xcross"
  spec.version       = Fastlane::Xcross::VERSION
  spec.authors       = ["Artemis Kushner"]
  spec.email         = ["hello@arxdeus.dev"]
  spec.summary       = "Build and sign Flutter, Compose Multiplatform, and Swift/Xcode iOS apps on Linux and Windows with xcross"
  spec.description   = "fastlane actions that install the xcross CLI, authenticate with an App Store Connect API key, and build signed or unsigned iOS .ipa/.app bundles without a Mac."
  spec.homepage      = "https://github.com/arxdeus/xcross"
  spec.license       = "AGPL-3.0-only"
  spec.metadata      = { "source_code_uri" => "https://github.com/arxdeus/xcross/tree/main/ci/fastlane" }
  spec.files         = Dir["lib/**/*.rb"] + %w[README.md]
  spec.require_paths = ["lib"]
  spec.required_ruby_version = ">= 2.6"

  spec.add_development_dependency("fastlane", ">= 2.210.0")
  spec.add_development_dependency("rake")
  spec.add_development_dependency("rspec", "~> 3.12")
end
