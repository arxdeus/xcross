#!/usr/bin/env bash
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

# xcross CI driver
# ================
#
# One script behind the official GitHub Action (action.yml) and the GitLab
# CI/CD component (ci/gitlab). Each subcommand is one CI step:
#
#   install-xcross     download a release, verify it, put it on PATH
#   install-toolchain  pinned Swift + `xcross setup --yes` (clang, lld, llvm)
#   sdk-cache-key      print the cache key and location of the Darwin SDK
#   darwin-sdk         `xcross sdk install` from an Xcode .xip, unless cached
#   auth               restore a signing state, sign in with an API key
#   build              `xcross flutter|compose|swift build`, report the artifact
#   upload             `xcross upload`: send the signed .ipa to TestFlight
#   cleanup            sign out and delete every secret the job wrote
#   export-signing-state  run locally: pack the signing identity for a secret
#
# Every input is an environment variable (see `usage`). Results go to
# $GITHUB_OUTPUT when it is set, and as XCROSS_* lines to
# $XCROSS_CI_OUTPUTS as XCROSS_OUTPUT_* (a GitLab dotenv report) when that is set. PATH and
# environment changes go to $GITHUB_PATH / $GITHUB_ENV, and to
# "$XCROSS_CI_HOME/env.sh", which callers without those files source.
#
# Requires bash 3.2+, curl, tar and sha256sum or shasum.

# Messages quote commands in backticks on purpose.
# shellcheck disable=SC2016

set -euo pipefail

XCROSS_REPO="${XCROSS_REPO:-arxdeus/xcross}"
# Release downloads; point it at a mirror for air-gapped runners.
XCROSS_RELEASES_URL="${XCROSS_RELEASES_URL:-https://github.com/$XCROSS_REPO/releases}"
XCROSS_CI_HOME="${XCROSS_CI_HOME:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/xcross-ci}"
XCROSS_DEFAULT_SWIFT_VERSION=6.4.0

usage() {
	cat <<'EOF'
Usage: xcross-ci.sh <command>

Commands and the environment variables they read:

  install-xcross      XCROSS_VERSION (latest | vX.Y.Z | preinstalled),
                      XCROSS_VERIFY_ATTESTATION (true | false)
  install-toolchain   XCROSS_TOOLCHAIN (auto | skip), XCROSS_SWIFT_VERSION,
                      XCROSS_SETUP_MANAGER, XCROSS_SWIFT_SHA256,
                      XCROSS_LLVM_VERSION (Windows)
  sdk-cache-key       XCROSS_XCODE_XIP, XCROSS_SDK_REVISION, XCROSS_SDK_CACHE_KEY
  darwin-sdk          XCROSS_XCODE_XIP (https URL, .xip path or Xcode.app),
                      XCROSS_SDK_REVISION, XCROSS_SDK_CACHE_KEY, XCROSS_FORCE_SDK
  auth                XCROSS_ASC_KEY_ID, XCROSS_ASC_ISSUER_ID,
                      XCROSS_ASC_PRIVATE_KEY (PEM or base64) or
                      XCROSS_ASC_PRIVATE_KEY_PATH, XCROSS_SIGNING_STATE
  build               XCROSS_FRAMEWORK (auto | flutter | compose | swift),
                      XCROSS_PROJECT_DIR, XCROSS_MODE, XCROSS_IPA, XCROSS_SIGN,
                      XCROSS_EXPORT_METHOD (development | app-store | ad-hoc),
                      XCROSS_UDID, XCROSS_DEVICE_ID, XCROSS_TARGET_PLATFORM,
                      XCROSS_TARGET, XCROSS_FLAVOR, XCROSS_BUILD_NAME,
                      XCROSS_BUILD_NUMBER, XCROSS_DART_DEFINES,
                      XCROSS_DART_DEFINE_FROM_FILE, XCROSS_SPLIT_DEBUG_INFO,
                      XCROSS_OBFUSCATE, XCROSS_TREE_SHAKE_ICONS, XCROSS_PUB,
                      XCROSS_BUNDLE_ID_OVERRIDE, XCROSS_APP_NAME, XCROSS_ENTRY,
                      XCROSS_IOS_APP_DIR, XCROSS_SWIFT_PROJECT, XCROSS_SCHEME,
                      XCROSS_PRODUCT, XCROSS_BUNDLE_ID_MODE,
                      XCROSS_APP_GROUP, XCROSS_OFFLINE, XCROSS_VERBOSE,
                      XCROSS_EXTRA_ARGS
  upload              XCROSS_UPLOAD_IPA (default: the .ipa the last build
                      wrote), XCROSS_APP_STORE_APP_ID, XCROSS_UPLOAD_WAIT,
                      XCROSS_UPLOAD_TIMEOUT (minutes), XCROSS_VERBOSE
  cleanup             (no inputs)
  export-signing-state  XCROSS_EXPORT_OUTPUT (file, default: stdout)

See https://xcross.sh/docs/ci for the full reference.
EOF
}

# ---------------------------------------------------------------------------
# Logging and CI plumbing
# ---------------------------------------------------------------------------

on_github() { [ "${GITHUB_ACTIONS:-}" = true ]; }

info() { printf '==> %s\n' "$*"; }

warn() {
	if on_github; then
		printf '::warning::%s\n' "$*"
	else
		printf 'warning: %s\n' "$*" >&2
	fi
}

die() {
	if on_github; then
		printf '::error::%s\n' "$*"
	fi
	printf 'error: %s\n' "$*" >&2
	exit 1
}

group_start() { if on_github; then printf '::group::%s\n' "$*"; else info "$*"; fi; }
group_end() { if on_github; then printf '::endgroup::\n'; fi; }

mask() { if on_github && [ -n "$1" ]; then printf '::add-mask::%s\n' "$1"; fi; }

truthy() {
	case "${1:-}" in
	1 | true | TRUE | True | yes | YES | Yes | on | ON) return 0 ;;
	*) return 1 ;;
	esac
}

env_file() { printf '%s/env.sh\n' "$XCROSS_CI_HOME"; }

# shell_quote <value>: single-quoted for `.`-sourcing.
shell_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

# ci_add_path <dir>: PATH for this script, later steps and env.sh.
ci_add_path() {
	export PATH="$1:$PATH"
	mkdir -p "$XCROSS_CI_HOME"
	printf 'export PATH=%s:"$PATH"\n' "$(shell_quote "$1")" >>"$(env_file)"
	if [ -n "${GITHUB_PATH:-}" ]; then
		native_path "$1" >>"$GITHUB_PATH"
	fi
}

# ci_set_env <name> <value>
ci_set_env() {
	export "$1=$2"
	mkdir -p "$XCROSS_CI_HOME"
	printf 'export %s=%s\n' "$1" "$(shell_quote "$2")" >>"$(env_file)"
	if [ -n "${GITHUB_ENV:-}" ]; then
		printf '%s=%s\n' "$1" "$2" >>"$GITHUB_ENV"
	fi
}

# ci_set_output <name> <value>: GitHub step output, GitLab dotenv line.
ci_set_output() {
	printf '  %s=%s\n' "$1" "$2"
	if [ -n "${GITHUB_OUTPUT:-}" ]; then
		printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
	fi
	if [ -n "${XCROSS_CI_OUTPUTS:-}" ]; then
		printf 'XCROSS_OUTPUT_%s=%s\n' "$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')" "$2" >>"$XCROSS_CI_OUTPUTS"
	fi
}

# ---------------------------------------------------------------------------
# Host
# ---------------------------------------------------------------------------

host_os() {
	case "$(uname -s)" in
	Linux) echo linux ;;
	Darwin) echo macos ;;
	MINGW* | MSYS* | CYGWIN*) echo windows ;;
	*) die "unsupported host: $(uname -s)" ;;
	esac
}

host_arch() {
	# Git Bash on Windows on ARM can be an emulated x64 process, so trust the
	# runner and the OS before uname.
	case "${RUNNER_ARCH:-}" in
	X64) echo x64 && return ;;
	ARM64) echo arm64 && return ;;
	esac
	case "${PROCESSOR_ARCHITEW6432:-${PROCESSOR_ARCHITECTURE:-$(uname -m)}}" in
	x86_64 | amd64 | AMD64) echo x64 ;;
	aarch64 | arm64 | ARM64) echo arm64 ;;
	*) die "unsupported CPU architecture: $(uname -m)" ;;
	esac
}

# native_path <path>: a Windows path under Git Bash, unchanged elsewhere.
native_path() {
	if [ "$(host_os)" = windows ] && command -v cygpath >/dev/null 2>&1; then
		cygpath -w "$1"
	else
		printf '%s\n' "$1"
	fi
}

# posix_path <path>: the inverse of native_path.
posix_path() {
	if [ "$(host_os)" = windows ] && command -v cygpath >/dev/null 2>&1; then
		cygpath -u "$1"
	else
		printf '%s\n' "$1"
	fi
}

# The xcross config directory: `%APPDATA%\xcross` on Windows,
# `${XDG_CONFIG_HOME:-~/.config}/xcross` elsewhere.
config_dir() {
	if [ "$(host_os)" = windows ]; then
		[ -n "${APPDATA:-}" ] || die 'APPDATA is not set'
		printf '%s/xcross\n' "$(posix_path "$APPDATA")"
	else
		printf '%s/xcross\n' "${XDG_CONFIG_HOME:-$HOME/.config}"
	fi
}

sdk_bundle() { printf '%s/swift-sdks/xcross-darwin.artifactbundle\n' "$(config_dir)"; }

sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | cut -d' ' -f1
	else
		shasum -a 256 "$1" | cut -d' ' -f1
	fi
}

sha256_text() {
	if command -v sha256sum >/dev/null 2>&1; then
		printf '%s' "$1" | sha256sum | cut -d' ' -f1
	else
		printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
	fi
}

download() {
	curl --fail --location --silent --show-error --retry 5 --retry-delay 5 \
		--retry-all-errors --output "$2" "$1"
}

base64_decode() {
	# GNU coreutils, busybox and macOS all accept -d; ignore stray newlines.
	tr -d ' \r\n' | base64 -d 2>/dev/null
}

xcross_exe() { command -v xcross 2>/dev/null || command -v xcross.exe 2>/dev/null || true; }

require_xcross() {
	[ -n "$(xcross_exe)" ] || die 'xcross is not on PATH; run install-xcross first'
}

# ---------------------------------------------------------------------------
# install-xcross
# ---------------------------------------------------------------------------

resolve_version() {
	version="${XCROSS_VERSION:-latest}"
	case "$version" in
	'' | latest)
		url="$(curl --fail --silent --show-error --location --retry 5 \
			--output /dev/null --write-out '%{url_effective}' \
			"$XCROSS_RELEASES_URL/latest")" ||
			die "could not resolve the latest xcross release"
		version="${url##*/}"
		case "$version" in
		v[0-9]*) ;;
		*) die "could not resolve the latest xcross release (got $url)" ;;
		esac
		;;
	v[0-9]*.[0-9]*.[0-9]*) ;;
	[0-9]*.[0-9]*.[0-9]*) version="v$version" ;;
	v[0-9]* | [0-9]*)
		# A moving major tag such as the action's `@v2`: the newest release
		# of that major, never the next major.
		major="${version#v}"
		major="${major%%.*}"
		set -- -H 'Accept: application/vnd.github+json'
		token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
		[ -z "$token" ] || set -- "$@" -H "Authorization: Bearer $token"
		version="$(curl --fail --silent --show-error --location --retry 5 "$@" \
			"${XCROSS_API_URL:-https://api.github.com}/repos/$XCROSS_REPO/releases?per_page=100" 2>/dev/null |
			grep -o "\"tag_name\": *\"v$major\.[0-9][0-9]*\.[0-9][0-9]*\"" |
			head -n 1 | sed 's/.*"\(v[^"]*\)"$/\1/')" || true
		if [ -z "$version" ]; then
			# Anonymous API calls are rate limited; the newest release still
			# answers when it belongs to the same major.
			version="$(XCROSS_VERSION=latest resolve_version)"
			case "$version" in
			v"$major".*) ;;
			*) die "could not list xcross releases to find the newest v$major (the latest is $version); set a full version like v$major.0.0" ;;
			esac
		fi
		;;
	*) die "XCROSS_VERSION must be latest, preinstalled or a release tag like v2.2.0 (got $version)" ;;
	esac
	printf '%s\n' "$version"
}

cmd_install_xcross() {
	if [ "${XCROSS_VERSION:-}" = preinstalled ]; then
		require_xcross
		info "Using the preinstalled $("$(xcross_exe)" --version)"
		ci_set_output xcross-version "$("$(xcross_exe)" --version | awk '{print $NF}')"
		return
	fi
	os="$(host_os)"
	arch="$(host_arch)"
	case "$os" in
	linux) asset="xcross-linux-$arch.tar.gz" ;;
	windows) asset="xcross-windows-$arch.zip" ;;
	macos) die 'xcross publishes no macOS binary. Build one with `./install.sh --local` and set the version to "preinstalled", or use Xcode directly on macOS runners.' ;;
	esac
	tag="$(resolve_version)"
	root="$XCROSS_CI_HOME/xcross/$tag"
	binary="$root/bin/xcross"
	[ "$os" = windows ] && binary="$binary.exe"
	if [ ! -x "$binary" ]; then
		group_start "Installing xcross $tag ($asset)"
		staging="$XCROSS_CI_HOME/download"
		rm -rf "$staging" "$root"
		mkdir -p "$staging" "$root"
		base="$XCROSS_RELEASES_URL/download/$tag"
		download "$base/$asset" "$staging/$asset"
		download "$base/$asset.sha256" "$staging/$asset.sha256"
		expected="$(awk '{print $1; exit}' "$staging/$asset.sha256")"
		actual="$(sha256_of "$staging/$asset")"
		[ "$expected" = "$actual" ] ||
			die "SHA-256 mismatch for $asset: expected $expected, got $actual"
		info "SHA-256 verified: $actual"
		if truthy "${XCROSS_VERIFY_ATTESTATION:-false}"; then
			if command -v gh >/dev/null 2>&1; then
				gh attestation verify "$staging/$asset" --repo "$XCROSS_REPO" \
					--signer-workflow "$XCROSS_REPO/.github/workflows/release.yml" ||
					die "build provenance of $asset could not be verified"
			else
				warn 'gh is not installed, so only the SHA-256 of the release was verified (not its build provenance)'
			fi
		fi
		case "$asset" in
		*.tar.gz) tar -xzf "$staging/$asset" -C "$root" ;;
		*.zip)
			if command -v unzip >/dev/null 2>&1; then
				unzip -q "$staging/$asset" -d "$root"
			else
				powershell -NoProfile -Command "Expand-Archive -LiteralPath '$(native_path "$staging/$asset")' -DestinationPath '$(native_path "$root")' -Force"
			fi
			;;
		esac
		chmod +x "$root"/bin/* 2>/dev/null || true
		rm -rf "$staging"
		group_end
	fi
	[ -x "$binary" ] || die "the $asset archive has no bin/xcross"
	ci_add_path "$root/bin"
	ci_set_env XCROSS_NO_UPDATE_CHECK 1
	info "$("$binary" --version)"
	ci_set_output xcross-version "$tag"
	ci_set_output xcross-path "$(native_path "$binary")"
}

# ---------------------------------------------------------------------------
# install-toolchain
# ---------------------------------------------------------------------------

as_root() {
	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	elif command -v sudo >/dev/null 2>&1; then
		sudo "$@"
	else
		die "installing system packages needs root or sudo: $*"
	fi
}

# Installs what the Swift download and its verification need, before
# `xcross setup` brings in everything else.
ensure_download_tools() {
	missing=""
	for tool in curl gpg tar gzip; do
		command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
	done
	[ -n "$missing" ] || return 0
	info "Installing$missing"
	if command -v apt-get >/dev/null 2>&1; then
		as_root env DEBIAN_FRONTEND=noninteractive apt-get update
		as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
			ca-certificates curl gnupg tar gzip
	elif command -v dnf >/dev/null 2>&1; then
		as_root dnf install -y ca-certificates curl gnupg2 tar gzip
	elif command -v pacman >/dev/null 2>&1; then
		as_root pacman -Sy --noconfirm --needed ca-certificates curl gnupg tar gzip
	else
		die "missing$missing and no supported package manager to install them"
	fi
}

# swift_platform: "<download dir> <archive suffix>" for this distro.
swift_platform() {
	[ -r /etc/os-release ] || die 'cannot identify this Linux distribution (/etc/os-release)'
	# shellcheck disable=SC1091
	id="$(. /etc/os-release && printf '%s' "$ID")"
	# shellcheck disable=SC1091
	version_id="$(. /etc/os-release && printf '%s' "${VERSION_ID:-}")"
	case "$id:$version_id" in
	ubuntu:24.04 | ubuntu:24.10 | ubuntu:25.* | ubuntu:26.*) platform=ubuntu2404 suffix=ubuntu24.04 ;;
	ubuntu:22.04 | ubuntu:23.*) platform=ubuntu2204 suffix=ubuntu22.04 ;;
	debian:12* | debian:13*) platform=debian12 suffix=debian12 ;;
	fedora:*) platform=fedora39 suffix=fedora39 ;;
	rhel:9* | rocky:9* | almalinux:9* | centos:9*) platform=ubi9 suffix=ubi9 ;;
	amzn:2) platform=amazonlinux2 suffix=amazonlinux2 ;;
	*) die "no Swift download for $id $version_id; install Swift yourself and set toolchain: skip" ;;
	esac
	if [ "$(host_arch)" = arm64 ]; then
		platform="$platform-aarch64"
		suffix="$suffix-aarch64"
	fi
	printf '%s %s\n' "$platform" "$suffix"
}

swift_matches() {
	tag="(swift-${1%.0}-RELEASE)"
	swift --version 2>/dev/null | grep -Fq "$tag"
}

install_swift_linux() {
	version="$1"
	if swift_matches "$version"; then
		info "Swift $version is already on PATH"
		return
	fi
	ensure_download_tools
	# `set -- $(...)` would swallow a failing swift_platform.
	platform_words="$(swift_platform)" || exit 1
	# shellcheck disable=SC2086
	set -- $platform_words
	platform="$1"
	suffix="$2"
	release="swift-$version-release"
	name="swift-$version-RELEASE"
	archive="$name-$suffix.tar.gz"
	root="$XCROSS_CI_HOME/swift-$version"
	if [ ! -x "$root/usr/bin/swift" ]; then
		group_start "Installing Swift $version ($platform)"
		work="$XCROSS_CI_HOME/swift-download"
		rm -rf "$work" "$root"
		mkdir -p "$work/gnupg" "$root"
		chmod 700 "$work/gnupg"
		base="https://download.swift.org/$release/$platform/$name"
		download "$base/$archive" "$work/$archive"
		download "$base/$archive.sig" "$work/$archive.sig"
		curl --fail --silent --show-error --location --compressed --retry 5 \
			https://www.swift.org/keys/all-keys.asc -o "$work/all-keys.asc"
		gpg --batch --quiet --homedir "$work/gnupg" --import "$work/all-keys.asc"
		gpg --batch --homedir "$work/gnupg" --verify "$work/$archive.sig" "$work/$archive" ||
			die "Swift signature verification failed for $archive"
		tar -xzf "$work/$archive" -C "$root" --strip-components=1
		rm -rf "$work"
		group_end
	fi
	ci_add_path "$root/usr/bin"
	swift_matches "$version" || die "Swift $version did not install correctly"
}

# llvm_dirs <config>: `toolchains.llvm` entries `xcross setup` recorded.
llvm_dirs() {
	[ -f "$1" ] || return 0
	awk '
		/^toolchains:[[:space:]]*$/ { in_tc = 1; next }
		in_tc && /^[^[:space:]]/ { in_tc = 0 }
		in_tc && /^[[:space:]]+llvm:/ {
			rest = $0; sub(/^[[:space:]]+llvm:[[:space:]]*/, "", rest)
			if (rest ~ /^\[/) {
				gsub(/[\[\]"'\'']/, "", rest); n = split(rest, parts, ",")
				for (i = 1; i <= n; i++) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", parts[i]); if (parts[i] != "") print parts[i] }
			} else if (rest != "") { gsub(/["'\'']/, "", rest); print rest }
			else { in_list = 1 }
			next
		}
		in_tc && in_list && /^[[:space:]]+-[[:space:]]/ {
			item = $0; sub(/^[[:space:]]+-[[:space:]]+/, "", item); gsub(/["'\'']/, "", item); print item; next
		}
		in_list && /^[[:space:]]+[A-Za-z_]+:/ { in_list = 0 }
	' "$1"
}

run_xcross_setup() {
	manager="$1"
	# A config file switches xcross into declarative mode, so the toolchain
	# directories setup records go to a scratch file instead of the real one.
	# xcross only records into an existing config, so seed an empty mapping.
	setup_config="$XCROSS_CI_HOME/setup-config.yaml"
	mkdir -p "$XCROSS_CI_HOME"
	printf '{}\n' >"$setup_config"
	group_start "xcross setup --yes${manager:+ --manager $manager}"
	set -- setup --yes
	[ -z "$manager" ] || set -- "$@" --manager "$manager"
	XCROSS_CONFIG="$(native_path "$setup_config")" "$(xcross_exe)" "$@"
	group_end
	for dir in $(llvm_dirs "$setup_config"); do
		dir="$(posix_path "$dir")"
		[ -d "$dir" ] && ci_add_path "$dir"
	done
	# pipx puts pymobiledevice3 here; harmless when it is absent.
	[ ! -d "$HOME/.local/bin" ] || ci_add_path "$HOME/.local/bin"
}

cmd_install_toolchain() {
	mode="${XCROSS_TOOLCHAIN:-auto}"
	case "$mode" in
	skip)
		info 'Toolchain installation skipped (toolchain: skip)'
		return
		;;
	auto) ;;
	*) die "XCROSS_TOOLCHAIN must be auto or skip (got $mode)" ;;
	esac
	require_xcross
	version="${XCROSS_SWIFT_VERSION:-$XCROSS_DEFAULT_SWIFT_VERSION}"
	case "$(host_os)" in
	linux)
		install_swift_linux "$version"
		manager="${XCROSS_SETUP_MANAGER:-}"
		run_xcross_setup "$manager"
		;;
	windows)
		script_dir="$(cd "$(dirname "$0")" && pwd)"
		shell=pwsh
		command -v pwsh >/dev/null 2>&1 || shell=powershell
		XCROSS_SWIFT_VERSION="$version" XCROSS_CI_HOME="$(native_path "$XCROSS_CI_HOME")" \
			"$shell" -NoProfile -ExecutionPolicy Bypass \
			-File "$(native_path "$script_dir/xcross-ci.ps1")" install-toolchain
		;;
	macos)
		run_xcross_setup brew
		;;
	esac
	# The PowerShell half verified its own tools; its PATH applies from the
	# next step on.
	if [ "$(host_os)" != windows ]; then
		for tool in swift clang clang++ llvm-ar ld64.lld; do
			command -v "$tool" >/dev/null 2>&1 ||
				die "$tool is not on PATH after the toolchain install"
		done
		swift --version 2>&1 | head -n 1
	fi
	ci_set_output swift-version "$version"
}

# ---------------------------------------------------------------------------
# Darwin SDK
# ---------------------------------------------------------------------------

# Never hash arbitrary URL segments: even the basename can be a credential.
xip_identity() {
	if [ -n "${XCROSS_SDK_REVISION:-}" ]; then
		printf 'revision:%s\n' "$XCROSS_SDK_REVISION"
		return
	fi
	local src="${XCROSS_XCODE_XIP:-}"
	src="${src%%\?*}"
	src="${src%%#*}"
	local name="${src##*/}"
	if [[ "$name" =~ ^Xcode_[0-9]{1,2}(\.[0-9]{1,2}){0,2}(_(beta|RC)(_[0-9]{1,2})?)?\.xip$ ]]; then
		printf '%s\n' "$name"
	fi
}

# sdk_key: what the extracted SDK depends on. The SDK is patched for one
# Swift toolchain, so a different Swift, xcross or Xcode means a new key.
sdk_key() {
	if [ -n "${XCROSS_SDK_CACHE_KEY:-}" ]; then
		printf '%s\n' "$XCROSS_SDK_CACHE_KEY"
		return
	fi
	identity="$(xip_identity)"
	if [ -z "$identity" ]; then
		warn 'Skipping Darwin SDK cache: set sdk-revision (XCROSS_SDK_REVISION) to a public Xcode build identifier.' >&2
		return 0
	fi
	swift_id="$(swift --version 2>/dev/null | head -n 1 || true)"
	[ -n "$swift_id" ] || swift_id="${XCROSS_SWIFT_VERSION:-$XCROSS_DEFAULT_SWIFT_VERSION}"
	xcross_id=""
	[ -z "$(xcross_exe)" ] || xcross_id="$("$(xcross_exe)" --version 2>/dev/null || true)"
	digest="$(sha256_text "$identity|$swift_id|$xcross_id")"
	printf 'xcross-darwin-%s-%s-%s\n' "$(host_os)" "$(host_arch)" "$(printf '%s' "$digest" | cut -c1-16)"
}

sdk_stamp() { printf '%s/.xcross-ci-key\n' "$(sdk_bundle)"; }

cmd_sdk_cache_key() {
	ci_set_output sdk-cache-key "$(sdk_key)"
	ci_set_output sdk-path "$(native_path "$(sdk_bundle)")"
}

sdk_installed() { [ -f "$(sdk_bundle)/info.json" ] && [ -f "$(sdk_bundle)/swift-sdk.json" ]; }

# actions/cache on Windows can restore a C: path onto the workspace drive
# (D:\Users\... instead of C:\Users\...). Move such a stray copy home.
relocate_restored_sdk() {
	[ "$(host_os)" = windows ] && [ -n "${GITHUB_WORKSPACE:-}" ] || return 0
	sdk_installed && return 0
	bundle="$(sdk_bundle)"
	workspace="$(posix_path "$GITHUB_WORKSPACE")"
	bundle_drive="$(printf '%s' "$bundle" | cut -d/ -f2)"
	workspace_drive="$(printf '%s' "$workspace" | cut -d/ -f2)"
	[ -n "$workspace_drive" ] && [ "$bundle_drive" != "$workspace_drive" ] || return 0
	stray="/$workspace_drive/${bundle#/"$bundle_drive"/}"
	[ -f "$stray/info.json" ] || return 0
	info "Moving the restored Darwin SDK from $stray to $bundle"
	rm -rf "$bundle"
	mkdir -p "$(dirname "$bundle")"
	mv "$stray" "$bundle"
}

cmd_darwin_sdk() {
	require_xcross
	relocate_restored_sdk
	bundle="$(sdk_bundle)"
	key="$(sdk_key)"
	# Caches with a fixed key (GitLab) can restore an SDK made for another
	# Swift or xcross. Rebuild it when there is an Xcode to rebuild from.
	if [ -z "$key" ] && [ -n "${XCROSS_XCODE_XIP:-}" ]; then
		# An opaque source cannot validate even a previously installed SDK.
		XCROSS_FORCE_SDK=true
	elif sdk_installed && [ -f "$(sdk_stamp)" ] && [ "$(cat "$(sdk_stamp)")" != "$key" ]; then
		if [ -n "${XCROSS_XCODE_XIP:-}" ]; then
			info 'The cached Darwin SDK was made for another Swift, xcross or Xcode; reinstalling it'
			XCROSS_FORCE_SDK=true
		elif [ -n "$key" ]; then
			warn 'The cached Darwin SDK was made for another Swift, xcross or Xcode, and no xcode-xip was given to rebuild it. If the build fails, pass xcode-xip or clear the cache.'
		fi
	fi
	if sdk_installed && ! truthy "${XCROSS_FORCE_SDK:-false}"; then
		info "Darwin SDK already installed at $bundle"
		ci_set_output sdk-path "$(native_path "$bundle")"
		ci_set_output sdk-installed false
		return
	fi
	src="${XCROSS_XCODE_XIP:-}"
	[ -n "$src" ] || die 'No Darwin SDK is installed and no Xcode .xip was given (xcode-xip). Download one from https://xcodereleases.com and pass its URL as a secret.'
	downloaded=""
	case "$src" in
	http://* | https://*)
		mask "$src"
		xip="$XCROSS_CI_HOME/Xcode.xip"
		mkdir -p "$XCROSS_CI_HOME"
		group_start 'Downloading Xcode .xip'
		curl --fail --location --silent --show-error --retry 5 --retry-delay 10 \
			--retry-all-errors --user-agent curl/8.5.0 --output "$xip" "$src" ||
			die 'could not download the Xcode .xip'
		ls -l "$xip"
		group_end
		downloaded="$xip"
		;;
	*)
		xip="$(posix_path "$src")"
		[ -e "$xip" ] || die "Xcode archive not found: $src"
		;;
	esac
	if [ -f "$xip" ] && [ "$(head -c 4 "$xip")" != 'xar!' ]; then
		[ -z "$downloaded" ] || rm -f "$downloaded"
		die 'the Xcode archive is not a .xip (no xar header); check the URL or file'
	fi
	group_start 'xcross sdk install'
	status=0
	"$(xcross_exe)" sdk install "$(native_path "$xip")" || status=$?
	group_end
	[ -z "$downloaded" ] || rm -f "$downloaded"
	[ "$status" -eq 0 ] || die "xcross sdk install failed ($status)"
	[ ! -d "$bundle" ] || printf '%s\n' "$key" >"$(sdk_stamp)"
	ci_set_output sdk-path "$(native_path "$bundle")"
	ci_set_output sdk-installed true
}

# ---------------------------------------------------------------------------
# auth
# ---------------------------------------------------------------------------

secrets_dir() { printf '%s/secrets\n' "$XCROSS_CI_HOME"; }

# signing_state_archive <value> <out>: a path to a .tar.gz or base64 file, or
# the base64 text itself.
signing_state_archive() {
	value="$1"
	out="$2"
	if [ "${#value}" -lt 4096 ] && [ -f "$(posix_path "$value" 2>/dev/null || printf '%s' "$value")" ]; then
		file="$(posix_path "$value")"
		if [ "$(head -c 2 "$file" | od -An -tx1 | tr -d ' \n')" = 1f8b ]; then
			cp "$file" "$out"
		else
			base64_decode <"$file" >"$out" || die 'signing-state file is neither a .tar.gz nor base64'
		fi
	else
		printf '%s' "$value" | base64_decode >"$out" || die 'signing-state is not valid base64'
	fi
	[ "$(head -c 2 "$out" | od -An -tx1 | tr -d ' \n')" = 1f8b ] ||
		die 'signing-state does not decode to a .tar.gz archive'
}

# validate_signing_state <archive>: only regular files and directories under
# the names xcross keeps its credentials in.
validate_signing_state() {
	tar -tzvf "$1" >"$1.verbose" || die 'signing-state is not a readable .tar.gz'
	while IFS= read -r line; do
		case "$line" in
		-* | d*) ;;
		*) die "signing-state may only hold regular files and directories (found: $line)" ;;
		esac
	done <"$1.verbose"
	tar -tzf "$1" >"$1.list"
	while IFS= read -r name; do
		name="${name#./}"
		case "$name" in
		'' | . | ./) continue ;;
		/* | *..*) die "signing-state entry escapes the config directory: $name" ;;
		signing | signing/ | signing/*) ;;
		grandslam-session.json | local.key | anisette-state.json) ;;
		*) die "unexpected signing-state entry: $name (allowed: signing/, grandslam-session.json, local.key, anisette-state.json)" ;;
		esac
	done <"$1.list"
	rm -f "$1.verbose"
}

restore_signing_state() {
	mkdir -p "$(secrets_dir)"
	chmod 700 "$(secrets_dir)"
	archive="$(secrets_dir)/signing-state.tar.gz"
	signing_state_archive "$1" "$archive"
	validate_signing_state "$archive"
	config="$(config_dir)"
	mkdir -p "$config"
	(umask 077 && tar -xzf "$archive" -C "$config" --no-same-owner)
	if grep -Fxq grandslam-session.json "$archive.list" || grep -Fxq ./grandslam-session.json "$archive.list"; then
		ci_set_env XCROSS_SESSION_BINDING key-only
	fi
	count="$(grep -c 'identity/cert.pem$' "$archive.list" || true)"
	rm -f "$archive" "$archive.list"
	info "Restored the signing state ($count signing identit$([ "$count" = 1 ] && echo y || echo ies))"
}

cmd_auth() {
	require_xcross
	key_id="${XCROSS_ASC_KEY_ID:-}"
	issuer_id="${XCROSS_ASC_ISSUER_ID:-}"
	key="${XCROSS_ASC_PRIVATE_KEY:-}"
	key_path="${XCROSS_ASC_PRIVATE_KEY_PATH:-}"
	if [ -z "${XCROSS_SIGNING_STATE:-}$key_id$issuer_id$key$key_path" ]; then
		info 'No credentials given; builds stay unsigned unless a session is already saved'
		return
	fi
	# Flag first: cleanup must remove a restored identity even when signing
	# in fails half way.
	ci_set_env XCROSS_CI_SIGNED_IN 1
	if [ -n "${XCROSS_SIGNING_STATE:-}" ]; then
		restore_signing_state "$XCROSS_SIGNING_STATE"
	fi
	if [ -n "$key_id$issuer_id$key$key_path" ]; then
		if [ -z "$key_id" ] || [ -z "$issuer_id" ] || [ -z "$key$key_path" ]; then
			die 'App Store Connect auth needs a key id, an issuer id and a private key (content or path)'
		fi
		if [ -n "$key" ]; then
			mkdir -p "$(secrets_dir)"
			chmod 700 "$(secrets_dir)"
			key_path="$(secrets_dir)/AuthKey_$key_id.p8"
			case "$key" in
			*'-----BEGIN'*) (umask 077 && printf '%s\n' "$key" >"$key_path") ;;
			*) (umask 077 && printf '%s' "$key" | base64_decode >"$key_path") ||
				die 'the App Store Connect private key is neither PEM nor base64' ;;
			esac
			grep -q -- '-----BEGIN PRIVATE KEY-----' "$key_path" ||
				die 'the App Store Connect private key is not a PKCS#8 .p8 key'
		else
			key_path="$(posix_path "$key_path")"
			[ -f "$key_path" ] || die "private key not found: $key_path"
		fi
		info "Signing in with App Store Connect API key $key_id"
		"$(xcross_exe)" auth --issuer-id "$issuer_id" --key-id "$key_id" \
			--private-key "$(native_path "$(cd "$(dirname "$key_path")" && pwd)/$(basename "$key_path")")"
	fi
}

# ---------------------------------------------------------------------------
# build
# ---------------------------------------------------------------------------

has_xcode_container() {
	for entry in *.xcworkspace *.xcodeproj; do
		[ -e "$entry" ] && return 0
	done
	return 1
}

has_swift_project_config() {
	[ -f xcross_project.yaml ] && grep -qE '^swift[[:space:]]*:' xcross_project.yaml
}

detect_framework() {
	case "${XCROSS_FRAMEWORK:-auto}" in
	flutter | compose | swift) printf '%s\n' "$XCROSS_FRAMEWORK" ;;
	auto | '')
		if [ -f pubspec.yaml ]; then
			echo flutter
		elif [ -f settings.gradle.kts ] || [ -f settings.gradle ] || [ -f build.gradle.kts ] || [ -f build.gradle ]; then
			echo compose
		elif [ -f Package.swift ] || has_xcode_container || has_swift_project_config; then
			echo swift
		else
			die "cannot tell the framework of $(pwd): no pubspec.yaml, Gradle build, Xcode project/workspace, Package.swift or swift section in xcross_project.yaml; set framework"
		fi
		;;
	*) die "framework must be auto, flutter, compose or swift (got $XCROSS_FRAMEWORK)" ;;
	esac
}

# add_lines <flag> <text>: one `<flag> <line>` pair per non-empty line.
add_lines() {
	flag="$1"
	while IFS= read -r line || [ -n "$line" ]; do
		line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
		[ -n "$line" ] || continue
		args+=("$flag" "$line")
	done <<EOF
$2
EOF
}

# The artifact path from the "Wrote ..." line, or the newest bundle.
parse_output_path() {
	sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$1" |
		sed -nE 's/.*Wrote (unsigned )?(.+\.(ipa|app|framework))( \(.*|[[:space:]]*|[[:space:]]+[0-9].*)$/\2/p' |
		tail -n 1
}

parse_signed_bundle_id() {
	sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g" "$1" |
		sed -nE 's/.*Wrote .* \(signed as ([^)]+)\).*/\1/p' | tail -n 1
}

# newest_artifact <marker>: the newest bundle written after <marker>, so a
# stale .ipa from an earlier build is never reported (or uploaded).
newest_artifact() {
	if [ "${XCROSS_TARGET_PLATFORM:-iphone}" = simulator ]; then
		# shellcheck disable=SC2012
		candidate="$(ls -1td build/xcross-ios-simulator/*.ipa build/xcross-ios-simulator/*.app \
			build/xcross-ios/simulator/*.ipa build/xcross-ios/simulator/*.app 2>/dev/null | head -n 1 || true)"
	else
		# shellcheck disable=SC2012
		candidate="$(ls -1td build/xcross-ios/*.ipa build/xcross-ios/*.app 2>/dev/null | head -n 1 || true)"
	fi
	[ -n "$candidate" ] && [ "$candidate" -nt "$1" ] && printf '%s\n' "$candidate"
	return 0
}

cmd_build() {
	# A failed or invalid new build must not leave the previous IPA queued
	# for a later explicit `upload` command.
	rm -f "$XCROSS_CI_HOME/last-artifact" "$XCROSS_CI_HOME/last-export-method"
	require_xcross
	project="${XCROSS_PROJECT_DIR:-.}"
	[ -d "$project" ] || die "project directory not found: $project"
	cd "$project"
	framework="$(detect_framework)"
	mode="${XCROSS_MODE:-release}"
	platform="${XCROSS_TARGET_PLATFORM:-iphone}"
	sign=false
	truthy "${XCROSS_SIGN:-false}" && sign=true
	ipa=false
	truthy "${XCROSS_IPA:-true}" && ipa=true
	method="${XCROSS_EXPORT_METHOD:-development}"
	case "$method" in
	'' | development) method=development ;;
	app-store | ad-hoc)
		# Distribution builds are always signed, for every registered device
		# (ad-hoc) or none (app-store), and only ship as an .ipa.
		sign=true
		ipa=true
		[ "$platform" = iphone ] || die "export-method $method applies to iphone builds only"
		[ -z "${XCROSS_UDID:-}${XCROSS_DEVICE_ID:-}" ] ||
			die "udid and device-id do not apply to export-method $method"
		[ "$method" != app-store ] || [ "$mode" = release ] ||
			die "export-method app-store needs mode release (got $mode)"
		;;
	*) die "export-method must be development, app-store or ad-hoc (got $method)" ;;
	esac
	# Fail before a long build that App Store Connect would reject anyway.
	if truthy "${XCROSS_UPLOAD:-false}" && [ "$method" != app-store ]; then
		die "upload needs export-method app-store (got $method)"
	fi

	args=()
	truthy "${XCROSS_VERBOSE:-false}" && args+=(--verbose)
	args+=("$framework" build)
	case "$framework" in
	flutter)
		command -v flutter >/dev/null 2>&1 || command -v flutter.bat >/dev/null 2>&1 ||
			die 'flutter is not on PATH; install Flutter before this step (for example subosito/flutter-action)'
		case "$mode" in
		debug | profile | release) args+=("--$mode") ;;
		*) die "mode must be debug, profile or release for Flutter (got $mode)" ;;
		esac
		[ -z "${XCROSS_TARGET:-}" ] || args+=(--target "$XCROSS_TARGET")
		[ -z "${XCROSS_FLAVOR:-}" ] || args+=(--flavor "$XCROSS_FLAVOR")
		[ -z "${XCROSS_BUILD_NAME:-}" ] || args+=(--build-name "$XCROSS_BUILD_NAME")
		[ -z "${XCROSS_BUILD_NUMBER:-}" ] || args+=(--build-number "$XCROSS_BUILD_NUMBER")
		add_lines --dart-define "${XCROSS_DART_DEFINES:-}"
		add_lines --dart-define-from-file "${XCROSS_DART_DEFINE_FROM_FILE:-}"
		[ -z "${XCROSS_SPLIT_DEBUG_INFO:-}" ] || args+=(--split-debug-info "$XCROSS_SPLIT_DEBUG_INFO")
		if truthy "${XCROSS_OBFUSCATE:-false}"; then
			[ -n "${XCROSS_SPLIT_DEBUG_INFO:-}" ] || die 'obfuscate requires split-debug-info'
			args+=(--obfuscate)
		fi
		case "${XCROSS_TREE_SHAKE_ICONS:-}" in
		'') ;;
		true) args+=(--tree-shake-icons) ;;
		false) args+=(--no-tree-shake-icons) ;;
		*) die "tree-shake-icons must be true or false (got $XCROSS_TREE_SHAKE_ICONS)" ;;
		esac
		case "${XCROSS_PUB:-}" in
		'' | true) ;;
		false) args+=(--no-pub) ;;
		*) die "pub must be true or false (got $XCROSS_PUB)" ;;
		esac
		;;
	compose)
		case "$mode" in
		debug | release) args+=(--configuration "$mode") ;;
		*) die "mode must be debug or release for Compose (got $mode)" ;;
		esac
		[ -z "${XCROSS_BUNDLE_ID_OVERRIDE:-}" ] || args+=(--bundle-id "$XCROSS_BUNDLE_ID_OVERRIDE")
		[ -z "${XCROSS_APP_NAME:-}" ] || args+=(--app-name "$XCROSS_APP_NAME")
		[ -z "${XCROSS_ENTRY:-}" ] || args+=(--entry "$XCROSS_ENTRY")
		[ -z "${XCROSS_IOS_APP_DIR:-}" ] || args+=(--ios-app-dir "$XCROSS_IOS_APP_DIR")
		;;
	swift)
		command -v swift >/dev/null 2>&1 || command -v swift.exe >/dev/null 2>&1 ||
			die 'swift is not on PATH; run install-toolchain (toolchain: auto) or install Swift before this step'
		case "$mode" in
		debug | release) args+=(--configuration "$mode") ;;
		*) die "mode must be debug or release for Swift (got $mode)" ;;
		esac
		[ -z "${XCROSS_SWIFT_PROJECT:-}" ] || args+=(--project "$XCROSS_SWIFT_PROJECT")
		[ -z "${XCROSS_SCHEME:-}" ] || args+=(--scheme "$XCROSS_SCHEME")
		[ -z "${XCROSS_PRODUCT:-}" ] || args+=(--product "$XCROSS_PRODUCT")
		[ -z "${XCROSS_BUNDLE_ID_OVERRIDE:-}" ] || args+=(--bundle-id "$XCROSS_BUNDLE_ID_OVERRIDE")
		[ -z "${XCROSS_APP_NAME:-}" ] || args+=(--app-name "$XCROSS_APP_NAME")
		;;
	esac
	case "$platform" in
	iphone | simulator) args+=(--target-platform "$platform") ;;
	*) die "target-platform must be iphone or simulator (got $platform)" ;;
	esac
	[ "$ipa" = false ] || args+=(--ipa)
	if [ "$method" != development ]; then
		args+=(--export-method "$method")
		if [ -z "$(ls "$(config_dir)"/signing/*/distribution/identity/cert.pem 2>/dev/null || true)" ]; then
			warn 'Signing for distribution without a saved distribution identity: xcross will issue a new Apple Distribution certificate in this run. Apple allows only a few per team and xcross never revokes them, so a few runs like this fill the team up. Save the identity once with `xcross-ci.sh export-signing-state` and pass it as signing-state. See https://xcross.sh/docs/distribution#ci'
		fi
	elif [ "$sign" = true ]; then
		[ "$platform" = iphone ] || die 'sign applies to iphone builds only'
		[ -n "${XCROSS_UDID:-}${XCROSS_DEVICE_ID:-}" ] ||
			die 'sign needs udid: CI has no attached device, so name the registered device to sign for'
		args+=(--sign)
		[ -z "${XCROSS_UDID:-}" ] || args+=(--udid "$XCROSS_UDID")
		[ -z "${XCROSS_DEVICE_ID:-}" ] || args+=(--device-id "$XCROSS_DEVICE_ID")
		if [ -z "$(ls "$(config_dir)"/signing/*/identity/cert.pem 2>/dev/null || true)" ]; then
			warn 'Signing without a saved signing identity: xcross will issue a new development certificate in this run, and when the team hits its certificate limit it revokes every development certificate on the team. Save the identity once with `xcross-ci.sh export-signing-state` and pass it as signing-state. See https://xcross.sh/docs/ci#signing-identity'
		fi
	fi
	if [ -n "${XCROSS_EXTRA_ARGS:-}" ]; then
		# Whitespace-separated on purpose: no shell evaluation of user input.
		# shellcheck disable=SC2206
		extra=($XCROSS_EXTRA_ARGS)
		args+=("${extra[@]}")
	fi

	case "${XCROSS_BUNDLE_ID_MODE:-}" in
	'') ;;
	original | prefixed) export XCROSS_BUNDLE_ID="$XCROSS_BUNDLE_ID_MODE" ;;
	*) die "bundle-id-mode must be original or prefixed (got $XCROSS_BUNDLE_ID_MODE)" ;;
	esac
	[ -z "${XCROSS_APP_GROUP:-}" ] || export XCROSS_APP_GROUP
	if truthy "${XCROSS_OFFLINE:-false}"; then export XCROSS_OFFLINE=1; else unset XCROSS_OFFLINE; fi
	export NO_COLOR=1

	if [ "$framework" = compose ] && ! truthy "${XCROSS_SKIP_COMPOSE_SETUP:-false}"; then
		group_start 'xcross compose setup'
		"$(xcross_exe)" compose setup
		group_end
	fi

	mkdir -p "$XCROSS_CI_HOME"
	log="$XCROSS_CI_HOME/build.log"
	started="$XCROSS_CI_HOME/build.started"
	: >"$started"
	# Coarse mtime filesystems: make the artifact strictly newer.
	sleep 1
	# dart-define values often carry API keys: show their names only.
	shown=""
	redact_next=false
	for arg in "${args[@]}"; do
		if [ "$redact_next" = true ]; then
			arg="${arg%%=*}=***"
			redact_next=false
		fi
		case "$arg" in --dart-define) redact_next=true ;; esac
		shown="$shown $arg"
	done
	info "xcross$shown"
	status=0
	"$(xcross_exe)" "${args[@]}" 2>&1 | tee "$log" || status=$?
	[ "$status" -eq 0 ] || die "xcross $framework build failed ($status)"

	path="$(parse_output_path "$log")"
	if [ -z "$path" ] || [ ! -e "$(posix_path "$path")" ]; then
		path="$(newest_artifact "$started")"
		[ -n "$path" ] || die 'the build succeeded but wrote no new .app or .ipa under build/'
		path="$(cd "$(dirname "$path")" && pwd)/$(basename "$path")"
	fi
	path="$(native_path "$(posix_path "$path")")"
	bundle_id="$(parse_signed_bundle_id "$log")"
	ci_set_output path "$path"
	case "$path" in
	*.ipa) ci_set_output ipa-path "$path" ;;
	*.app) ci_set_output app-path "$path" ;;
	esac
	ci_set_output signed "$sign"
	printf '%s\n' "$path" >"$XCROSS_CI_HOME/last-artifact"
	printf '%s\n' "$method" >"$XCROSS_CI_HOME/last-export-method"
	rm -f "$started"
	ci_set_output export-method "$method"
	ci_set_output framework "$framework"
	[ -z "$bundle_id" ] || ci_set_output bundle-id "$bundle_id"
	# shellcheck disable=SC2012
	dsym="$(ls -1d "$(dirname "$(posix_path "$path")")"/*.dSYM 2>/dev/null | head -n 1 || true)"
	[ -z "$dsym" ] || ci_set_output dsym-path "$(native_path "$dsym")"
	if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
		{
			printf '### xcross %s build\n\n' "$framework"
			printf '| | |\n|---|---|\n'
			printf '| Artifact | `%s` |\n' "$path"
			printf '| Mode | %s |\n' "$mode"
			printf '| Signed | %s |\n' "$([ "$sign" = true ] && printf '%s, %s' "$method" "${bundle_id:-$method}" || echo no)"
		} >>"$GITHUB_STEP_SUMMARY"
	fi
}

# ---------------------------------------------------------------------------
# upload
# ---------------------------------------------------------------------------

cmd_upload() {
	require_xcross
	ipa="${XCROSS_UPLOAD_IPA:-}"
	if [ -z "$ipa" ] && [ -f "$XCROSS_CI_HOME/last-artifact" ]; then
		ipa="$(cat "$XCROSS_CI_HOME/last-artifact")"
	fi
	case "${XCROSS_UPLOAD_TIMEOUT:-}" in
	'') ;;
	*[!0-9]* | 0) die "upload-timeout must be a positive number of minutes (got $XCROSS_UPLOAD_TIMEOUT)" ;;
	esac
	[ -n "$ipa" ] || die 'upload needs an .ipa: run build first or set XCROSS_UPLOAD_IPA'
	case "$ipa" in
	*.ipa) ;;
	*) die "upload needs an .ipa, not $ipa (build with ipa: true)" ;;
	esac
	[ -f "$(posix_path "$ipa")" ] || die "no such .ipa: $ipa"
	# The .ipa the last build wrote (the action passes it explicitly too).
	if [ -f "$XCROSS_CI_HOME/last-artifact" ] && [ "$ipa" = "$(cat "$XCROSS_CI_HOME/last-artifact")" ] &&
		[ -f "$XCROSS_CI_HOME/last-export-method" ]; then
		built_method="$(cat "$XCROSS_CI_HOME/last-export-method")"
		[ "$built_method" = app-store ] ||
			die "the .ipa was built with export-method $built_method; App Store Connect only accepts app-store builds"
	fi
	args=()
	truthy "${XCROSS_VERBOSE:-false}" && args+=(--verbose)
	args+=(upload "$ipa")
	[ -z "${XCROSS_APP_STORE_APP_ID:-}" ] || args+=(--app-id "$XCROSS_APP_STORE_APP_ID")
	truthy "${XCROSS_UPLOAD_WAIT:-true}" || args+=(--no-wait)
	[ -z "${XCROSS_UPLOAD_TIMEOUT:-}" ] || args+=(--timeout "$XCROSS_UPLOAD_TIMEOUT")
	export NO_COLOR=1
	mkdir -p "$XCROSS_CI_HOME"
	log="$XCROSS_CI_HOME/upload.log"
	info "xcross ${args[*]}"
	status=0
	"$(xcross_exe)" "${args[@]}" 2>&1 | tee "$log" || status=$?
	[ "$status" -eq 0 ] || die "xcross upload failed ($status)"
	upload_id="$(sed 's/\x1b\[[0-9;]*m//g' "$log" | sed -n 's/.*Upload id[[:space:]]*\([^[:space:]]*\).*/\1/p' | tail -n 1)"
	[ -z "$upload_id" ] || ci_set_output upload-id "$upload_id"
	if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
		printf '\nUploaded `%s` to App Store Connect%s.\n' "$(basename "$ipa")" "${upload_id:+ (upload $upload_id)}" >>"$GITHUB_STEP_SUMMARY"
	fi
}

# ---------------------------------------------------------------------------
# cleanup / export-signing-state
# ---------------------------------------------------------------------------

cmd_cleanup() {
	if [ "${XCROSS_CI_SIGNED_IN:-}" = 1 ]; then
		if [ -n "$(xcross_exe)" ]; then
			"$(xcross_exe)" auth clean || warn 'xcross auth clean failed'
		fi
		# Belt and braces when xcross is gone or auth clean failed.
		config="$(config_dir)"
		rm -rf "$config/signing" "$config/appstoreconnect.json" "$config/grandslam-session.json" \
			"$config/local.key" "$config/anisette-state.json"
	fi
	rm -rf "$(secrets_dir)" "$XCROSS_CI_HOME/build.log" "$XCROSS_CI_HOME/upload.log" "$XCROSS_CI_HOME/Xcode.xip"
	info 'Removed credentials written by this job'
}

cmd_export_signing_state() {
	config="$(config_dir)"
	[ -d "$config" ] || die "no xcross config directory at $config"
	cd "$config"
	set --
	# Identities only: profiles are cheap to re-issue and expire anyway.
	for dir in signing/*/identity signing/*/distribution/identity; do
		[ -f "$dir/cert.pem" ] && set -- "$@" "$dir"
	done
	[ "$#" -gt 0 ] || die "no signing identity under $config/signing. Run one signed build first (xcross flutter build --sign -u <UDID>) with the account CI will use."
	if [ -f grandslam-session.json ]; then
		set -- "$@" grandslam-session.json local.key
		[ ! -f anisette-state.json ] || set -- "$@" anisette-state.json
		printf 'note: the Apple ID session is included. It only opens on CI when it was created with\n      XCROSS_SESSION_BINDING=key-only xcross auth --apple-id <email>\n' >&2
	fi
	# No AppleDouble (._*) entries from macOS tar.
	export COPYFILE_DISABLE=1
	printf 'Packing: %s\n' "$*" >&2
	printf 'warning: the output holds private keys. Store it only as a CI secret.\n' >&2
	if [ -n "${XCROSS_EXPORT_OUTPUT:-}" ]; then
		(umask 077 && tar -czf - "$@" | base64 | tr -d '\n' >"$XCROSS_EXPORT_OUTPUT")
		printf 'Wrote %s\n' "$XCROSS_EXPORT_OUTPUT" >&2
	else
		tar -czf - "$@" | base64 | tr -d '\n'
		printf '\n'
	fi
}

main() {
	# RUNNER_TEMP is a Windows path under Git Bash; keep one form internally.
	XCROSS_CI_HOME="$(posix_path "$XCROSS_CI_HOME")"
	[ "$#" -ge 1 ] || {
		usage >&2
		exit 64
	}
	command="$1"
	shift
	case "$command" in
	install-xcross) cmd_install_xcross "$@" ;;
	install-toolchain) cmd_install_toolchain "$@" ;;
	sdk-cache-key) cmd_sdk_cache_key "$@" ;;
	darwin-sdk) cmd_darwin_sdk "$@" ;;
	auth) cmd_auth "$@" ;;
	build) cmd_build "$@" ;;
	upload) cmd_upload "$@" ;;
	cleanup) cmd_cleanup "$@" ;;
	export-signing-state) cmd_export_signing_state "$@" ;;
	-h | --help | help) usage ;;
	*)
		usage >&2
		exit 64
		;;
	esac
}

if [ "${XCROSS_CI_SOURCED:-}" != 1 ]; then
	main "$@"
fi
