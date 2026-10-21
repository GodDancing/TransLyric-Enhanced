#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
failures=0

pass() {
    printf 'OK   %s\n' "$1"
}

warn() {
    printf 'WARN %s\n' "$1"
}

fail() {
    printf 'FAIL %s\n' "$1"
    failures=$((failures + 1))
}

printf 'TransLyric Enhanced environment check\n\n'

if [[ "$(uname -s)" == "Darwin" ]]; then
    pass "macOS detected"
else
    fail "macOS is required for the current Theos build"
fi

if command -v xcode-select >/dev/null 2>&1; then
    developer_dir="$(xcode-select -p 2>/dev/null || true)"
    if [[ -n "$developer_dir" ]]; then
        pass "Xcode developer directory: $developer_dir"
    else
        fail "Xcode Command Line Tools are not selected"
    fi
else
    fail "xcode-select is unavailable; install Xcode Command Line Tools"
fi

if command -v xcrun >/dev/null 2>&1 && xcrun --find clang >/dev/null 2>&1; then
    pass "xcrun can locate clang"
else
    fail "xcrun cannot locate clang"
fi

if command -v make >/dev/null 2>&1; then
    pass "make found at $(command -v make)"
else
    fail "make is missing"
fi

if [[ -z "${THEOS:-}" && -f "$ROOT_DIR/tools/theos/makefiles/common.mk" ]]; then
    THEOS="$ROOT_DIR/tools/theos"
    warn "THEOS was not set; using the repository-local Theos checkout"
fi

if [[ -n "${THEOS:-}" ]]; then
    if [[ -f "$THEOS/makefiles/common.mk" ]]; then
        pass "Theos found at $THEOS"
    else
        fail "THEOS does not point to a valid Theos checkout: $THEOS"
    fi

    if [[ -d "$THEOS/sdks/iPhoneOS16.5.sdk" ]]; then
        pass "iPhoneOS16.5.sdk found"
    else
        fail "iPhoneOS16.5.sdk is missing from $THEOS/sdks"
    fi

    if [[ -f "$THEOS/vendor/mod/roothide/package.mk" ]]; then
        pass "roothide packaging support found"
    else
        fail "this Theos checkout does not provide roothide packaging support"
    fi
else
    fail "THEOS is not set"
fi

if [[ -z "${PREFERENCES_FRAMEWORK_DIR:-}" && \
      -f "$ROOT_DIR/tools/frameworks/Preferences.framework/Preferences.tbd" ]]; then
    PREFERENCES_FRAMEWORK_DIR="$ROOT_DIR/tools/frameworks"
    warn "PREFERENCES_FRAMEWORK_DIR was not set; using the repository-local framework stub"
fi

if [[ -n "${PREFERENCES_FRAMEWORK_DIR:-}" ]]; then
    if [[ -f "$PREFERENCES_FRAMEWORK_DIR/Preferences.framework/Preferences.tbd" ]]; then
        pass "Preferences.framework link stub found"
    else
        fail "Preferences.framework/Preferences.tbd is missing under $PREFERENCES_FRAMEWORK_DIR"
    fi
else
    fail "PREFERENCES_FRAMEWORK_DIR is not set"
fi

if command -v ldid >/dev/null 2>&1; then
    pass "ldid found at $(command -v ldid)"
else
    fail "ldid is missing"
fi

if command -v dpkg >/dev/null 2>&1; then
    pass "dpkg found at $(command -v dpkg)"
else
    fail "dpkg is missing"
fi

if command -v dpkg-deb >/dev/null 2>&1; then
    pass "dpkg-deb found at $(command -v dpkg-deb)"
else
    fail "dpkg-deb is missing"
fi

printf '\n'

if (( failures > 0 )); then
    cat <<'EOF'
Environment check failed.

Next steps:
  1. Install the missing macOS build dependencies with your preferred package manager.
  2. Point THEOS at a Theos checkout that supports roothide packaging.
  3. Put iPhoneOS16.5.sdk under "$THEOS/sdks".
  4. Point PREFERENCES_FRAMEWORK_DIR at a directory containing
     Preferences.framework/Preferences.tbd.
  5. Re-run ./setup.sh.

This script never downloads dependencies or changes system configuration.
EOF
    exit 1
fi

cat <<EOF
Environment check passed.

For a new shell, export the paths used by this build:
  export THEOS="$THEOS"
  export PREFERENCES_FRAMEWORK_DIR="$PREFERENCES_FRAMEWORK_DIR"

Then build and package:
  make clean package

Host tests are listed in CLAUDE.md and CONTRIBUTING.md.
EOF
