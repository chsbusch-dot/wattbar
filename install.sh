#!/usr/bin/env bash
# One-line install:
#   curl -fsSL https://raw.githubusercontent.com/chsbusch-dot/wattbar/main/install.sh | bash
# Downloads the source, compiles it on this Mac with build.sh and installs /Applications/WattBar.app.
# Needs macOS 13 or later and the Xcode Command Line Tools (swiftc).
# WATTBAR_TARBALL overrides the source tarball (for testing a local build).
set -euo pipefail

TARBALL="${WATTBAR_TARBALL:-https://github.com/chsbusch-dot/wattbar/archive/refs/heads/main.tar.gz}"
SRC=""

die() {
  echo "WattBar install: $*" >&2
  exit 1
}

# Everything runs inside main so bash has read the whole script before any step starts:
# with curl | bash, stdin is the script itself.
main() {
  [[ "$(uname -s)" == "Darwin" ]] || die "WattBar runs on macOS only."
  local version major
  version="$(sw_vers -productVersion)"
  major="${version%%.*}"
  ((major >= 13)) || die "WattBar needs macOS 13 or later. This Mac runs ${version}."

  if ! xcode-select -p > /dev/null 2>&1 || ! xcrun --find swiftc > /dev/null 2>&1; then
    xcode-select --install > /dev/null 2>&1 || true
    die "WattBar is compiled on your Mac and needs the Xcode Command Line Tools. Install them from the dialog that just opened, then run this command again."
  fi

  SRC="$(mktemp -d)"
  trap 'rm -rf "${SRC}"' EXIT
  echo "downloading WattBar"
  curl -fsSL "${TARBALL}" | tar -xz -C "${SRC}" --strip-components=1
  [[ -f "${SRC}/build.sh" && -f "${SRC}/main.swift" ]] || die "the download has no build.sh or main.swift."
  bash "${SRC}/build.sh" < /dev/null
}

main "$@"
