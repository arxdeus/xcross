#!/usr/bin/env sh
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

# xcross host setup for macOS (Homebrew).
#
# Usage: sh brew.sh [-y|--yes]
#
# Run it as your normal user: Homebrew refuses root. Installs lld and llvm
# (keg-only, so xcross is told where they live instead of relying on PATH),
# checks for a Swift toolchain (Xcode, Command Line Tools or swiftly), and
# installs pymobiledevice3 with pipx. Every third-party installer is announced
# with its name and URL and needs a "y" before it runs. -y (or
# XCROSS_SETUP_ASSUME_YES=1, which `xcross setup --yes` sets) accepts those
# prompts up front.
set -eu

assume_yes="${XCROSS_SETUP_ASSUME_YES:-0}"
for arg in "$@"; do
	case "$arg" in
	-y | --yes) assume_yes=1 ;;
	-h | --help)
		printf 'Usage: sh brew.sh [-y|--yes]\n  -y, --yes  run third-party installers (swiftly) without asking\n'
		exit 0
		;;
	*)
		printf 'error: unknown argument: %s\n' "$arg" >&2
		exit 2
		;;
	esac
done

info() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

# confirm <name> <url> <what it does>: ask before running remote code.
confirm() {
	printf '\nxcross setup wants to download and run %s\n' "$1"
	printf '  from: %s\n' "$2"
	printf '  what: %s\n' "$3"
	if [ "$assume_yes" = 1 ]; then
		printf 'Proceeding (--yes).\n'
		return 0
	fi
	if ! (exec </dev/tty) 2>/dev/null; then
		warn "no terminal to confirm $1; skipping it (re-run with --yes to accept)"
		return 1
	fi
	printf 'Run %s? [y/N] ' "$1" >/dev/tty
	read -r answer </dev/tty || answer=""
	case "$answer" in
	y | Y | yes | YES | Yes) return 0 ;;
	*)
		printf 'Skipped %s.\n' "$1"
		return 1
		;;
	esac
}

# record <key=value>: report a tool directory to xcross (XCROSS_SETUP_RESULT),
# which stores it in the user's config toolchains.
record() {
	[ -n "${XCROSS_SETUP_RESULT:-}" ] || return 0
	printf '%s\n' "$1" >>"$XCROSS_SETUP_RESULT"
}

[ "$(uname -s)" = Darwin ] || die 'brew.sh is for macOS; use the setup script for your package manager'
[ "$(id -u)" -ne 0 ] || die 'run this script as your normal user, not root; Homebrew refuses root'
command -v brew >/dev/null 2>&1 ||
	die 'Homebrew is required for xcross setup on macOS. Install it from https://brew.sh and retry.'

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
trap 'exit 130' HUP INT TERM

# ---------------------------------------------------------------------------
# LLVM (clang, clang++, llvm-ar, ld64.lld)
# ---------------------------------------------------------------------------

info 'Installing Homebrew packages: lld llvm'
brew install lld llvm

# Both formulae are keg-only: their bin directories are not on PATH, so tell
# xcross where they are.
llvm_dirs=""
for formula in lld llvm; do
	prefix="$(brew --prefix "$formula" 2>/dev/null || true)"
	if [ -n "$prefix" ] && [ -d "$prefix/bin" ]; then
		record "llvm=$prefix/bin"
		llvm_dirs="$llvm_dirs:$prefix/bin"
	else
		warn "could not locate the $formula keg (brew --prefix $formula)"
	fi
done
[ -z "$llvm_dirs" ] || PATH="${llvm_dirs#:}:$PATH"
hash -r 2>/dev/null || true

# ---------------------------------------------------------------------------
# Swift (Xcode / Command Line Tools / swiftly)
# ---------------------------------------------------------------------------

load_swiftly_env() {
	env_sh="${SWIFTLY_HOME_DIR:-$HOME/.swiftly}/env.sh"
	[ -f "$env_sh" ] || return 0
	set +u
	# shellcheck disable=SC1090
	. "$env_sh"
	set -u
	hash -r 2>/dev/null || true
}

# /usr/bin/swift is a shim that fails without Xcode or the CLT.
has_swift() { swift --version >/dev/null 2>&1; }

load_swiftly_env
if ! has_swift; then
	swiftly_url=https://download.swift.org/swiftly/darwin/swiftly.pkg
	if confirm swiftly "$swiftly_url" "installs the swiftly toolchain manager and the latest Swift release into your home directory (alternative: xcode-select --install)"; then
		curl -fsSL "$swiftly_url" -o "$work_dir/swiftly.pkg"
		# Refuse an unsigned or tampered package.
		pkgutil --check-signature "$work_dir/swiftly.pkg" >/dev/null ||
			die 'swiftly.pkg signature check failed'
		installer -pkg "$work_dir/swiftly.pkg" -target CurrentUserHomeDirectory
		"$HOME/.swiftly/bin/swiftly" init --assume-yes --quiet-shell-followup
		load_swiftly_env
	fi
fi
if has_swift; then
	swift_bin="$(command -v swift)"
	case "$swift_bin" in
	/usr/bin/*) ;;
	*) record "swift=${swift_bin%/*}" ;;
	esac
fi

# ---------------------------------------------------------------------------
# pymobiledevice3 (pipx)
# ---------------------------------------------------------------------------

if command -v pipx >/dev/null 2>&1; then
	pipx_cmd=pipx
elif brew install pipx && command -v pipx >/dev/null 2>&1; then
	pipx_cmd=pipx
else
	info 'Installing pipx with pip'
	python3 -m pip install --user --break-system-packages pipx 2>/dev/null ||
		python3 -m pip install --user pipx
	pipx_cmd="python3 -m pipx"
fi
info 'Installing pymobiledevice3 with pipx'
$pipx_cmd install pymobiledevice3
$pipx_cmd upgrade pymobiledevice3 || warn 'could not upgrade pymobiledevice3'
$pipx_cmd ensurepath || warn 'pipx ensurepath failed; add ~/.local/bin to PATH'
PATH="$HOME/.local/bin:$PATH"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

problems=""
for tool in clang clang++ llvm-ar ld64.lld; do
	command -v "$tool" >/dev/null 2>&1 || problems="$problems
  - $tool not found (from brew install lld llvm)"
done
has_swift || problems="$problems
  - swift is not installed; install Xcode or run: xcode-select --install"
command -v pymobiledevice3 >/dev/null 2>&1 || problems="$problems
  - pymobiledevice3 is not on PATH"

if [ -n "$problems" ]; then
	printf '\nSetup finished with problems:%s\n' "$problems" >&2
	exit 1
fi
info 'xcross requirements installed. Open a new shell so PATH changes from pipx take effect.'
