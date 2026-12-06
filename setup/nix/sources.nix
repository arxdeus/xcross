# Pinned upstream binaries. Bump with:
#
#   nix store prefetch-file --json <url> | jq -r .hash
#
# The xcross archives are the GitHub release assets; their SHA256SUMS.txt
# covers the same files.
{
  xcross = rec {
    version = "2.1.3";
    sources = {
      x86_64-linux = {
        url = "https://github.com/arxdeus/xcross/releases/download/v${version}/xcross-linux-x64.tar.gz";
        hash = "sha256-O/nWO8BQ90/s2BVUp2ADIa4BaJIRi/S3I915W2b7prc=";
      };
      aarch64-linux = {
        url = "https://github.com/arxdeus/xcross/releases/download/v${version}/xcross-linux-arm64.tar.gz";
        hash = "sha256-2G1Glh7VTsFYD11AcxsgfrZeg4HF2uMIcUtU7/bqvok=";
      };
    };
  };

  # Keep in sync with SWIFT_VERSION in .github/workflows/integration.yml and
  # min_swift in setup/*.sh.
  swift = rec {
    version = "6.4.0";
    sources = {
      x86_64-linux = {
        url = "https://download.swift.org/swift-${version}-release/ubuntu2404/swift-${version}-RELEASE/swift-${version}-RELEASE-ubuntu24.04.tar.gz";
        hash = "sha256-afeytNvOYJC2ySGUtxFJoFfhYmkJO1qd3tOK/EoFCU4=";
      };
      aarch64-linux = {
        url = "https://download.swift.org/swift-${version}-release/ubuntu2404-aarch64/swift-${version}-RELEASE/swift-${version}-RELEASE-ubuntu24.04-aarch64.tar.gz";
        hash = "sha256-IerP5XEZRxfSacweADBTO77mEx396CzU+c+8JRLjVKk=";
      };
    };
  };
}
