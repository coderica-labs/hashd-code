#!/usr/bin/env bash
# scripts/install-tools.sh -- install external binaries hashd depends on.
#
# Single source of truth for external tool installation. Consumed by:
#   - `task tools:install` (source developers, directly)
#   - `dist/install.sh`    (wheel users, fetched over HTTPS at install time)
#
# Tools land in ${HASHD_TOOLS_DIR:-~/.hashd/tools/bin} so both flows
# populate the bundled-tools location used by server-side checks and
# client-side TUI rendering.
#
# Idempotent: if the installed binary reports the expected version,
# re-runs are a no-op. Stale installs (wrong version) are replaced.
#
# Scope: released hashd platforms: Linux x86_64/aarch64 and macOS arm64.
# Windows and Intel macOS are not supported.

set -euo pipefail

TOOLS_DIR="${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}"
mkdir -p "$TOOLS_DIR"

# ---------------------------------------------------------------------
# Platform detection (OS only; arch mapping is per-tool below because
# different tools name their assets differently: gitleaks uses x64,
# git-delta uses Rust target triples, etc.).
#
# dist/install.sh passes HASHD_TOOLS_OS/HASHD_TOOLS_ARCH from the same
# runtime platform it uses to select the wheel. Source checkouts use uname.
# ---------------------------------------------------------------------
DETECTED_OS="${HASHD_TOOLS_OS:-$(uname -s)}"
case "$DETECTED_OS" in
    Linux|linux)  OS=linux ;;
    Darwin|darwin|macosx) OS=darwin ;;
    *)
        echo "install-tools: unsupported OS: $DETECTED_OS" >&2
        exit 1
        ;;
esac

RAW_ARCH="${HASHD_TOOLS_ARCH:-$(uname -m)}"

# Pinned tool versions, hoisted to top level so scripts/check-external-assets.sh
# can read them as the single source of truth.
GITLEAKS_VERSION="8.30.1"
# hashd's own build of gitleaks GITLEAKS_VERSION: upstream's source, unchanged, compiled with
# GITLEAKS_BUILD_GO, because upstream's release is built with Go 1.24.11 (CVE-2025-68121).
# scripts/build-gitleaks.sh builds it reproducibly; vendor/gitleaks-hashd.md says how to publish
# it and when to go back to upstream's archives.
GITLEAKS_BUILD_GO="go1.26.5"
# hashd's own release carries these archives beside its wheels: the installer passes the release it
# installs (HASHD_RELEASE_TAG) and they come from that release; an install with no release of its own
# (a source checkout) takes the latest release's, the same bytes until these pins change.
GITLEAKS_RELEASES="https://github.com/coderica-labs/hashd-code/releases"
# Archive and binary checksums, as scripts/build-gitleaks.sh prints them.
GITLEAKS_SHA_LINUX_X64="f3ca7eb6b47419e7bf942f3fecdba1c5c90e4d4efe8f1784b11b8452d0949892"
GITLEAKS_BINARY_SHA_LINUX_X64="0a20deeec2601dc3cc5368f0e965f3db85ab8153e01bf1d8f022607d48c11a6b"
GITLEAKS_SHA_LINUX_ARM64="2de1013812e2312357d286b4b32fa2d82e697746e47fdb254312ca5632171d1e"
GITLEAKS_BINARY_SHA_LINUX_ARM64="5eedaacdba83211ed31504ba8e34d290d2fa7afdd39c5751c1c8f16a9125a640"
GITLEAKS_SHA_DARWIN_X64="2445d5cdfc4e630bbc78a077c89094e9c929504628235c6945352e8c5e401462"
GITLEAKS_BINARY_SHA_DARWIN_X64="be18e76d124bc5274dc2a9a5d11f9534b85d5dd4ffab79a92cd53bbb655a430a"
GITLEAKS_SHA_DARWIN_ARM64="951ad6dd6581cffba9775db447937c12328175aafbcf7139d339aa63d445021a"
GITLEAKS_BINARY_SHA_DARWIN_ARM64="cd44692da9905deb7260a7d83486a8d6091442e06ddc91658ce6d5612ed31e17"
DELTA_VERSION="0.19.2"
RIPGREP_VERSION="14.1.1"
# Temporal is the execution engine's sidecar. Version pinned; bumps go
# in a dedicated PR alongside the Go-side pin (server/internal/temporal).
TEMPORAL_VERSION="1.31.5"
# Forge CLIs. hashd invokes these by absolute path out of TOOLS_DIR and never
# from PATH, so a user's own gh/tea can neither shadow nor break it. A project
# only needs its own forge's CLI; the rest are inert.
GH_VERSION="2.93.0"
GLAB_VERSION="1.101.0"
BKT_VERSION="0.31.1" # First release with token-only Cloud Bearer authentication.
TEA_VERSION="0.14.1"

# Refreshed together with vendor/playwright by refresh-browser-deps.py before
# minor/major release candidates. Installers never resolve a floating latest.
BROWSER_NODE_VERSION="26.15.1"
BROWSER_NODE_SHA_LINUX_X64="1866b4e5a0116e006cdffd40c32980429760613406df18fa5e8900efd0a662cd"
BROWSER_NODE_SHA_LINUX_ARM64="445cbe20f8dd106dabd470c81bcb0f7758684dac81dc2b68dffcb8af6de927b5"
BROWSER_NODE_SHA_DARWIN_ARM64="61736b6519adcc3142aba5a7cffe0763cd750f96b58a27ea4c95f109d9fe6515"
# Node's Linux builds link libatomic.so.1, which minimal images (Ubuntu's
# among them) do not ship; the runtime carries its own copy in node/lib-hashd.
# Julia's CompilerSupportLibraries_jll publishes it, built against glibc 2.17,
# in a gzip tarball: gzip is the one decompressor a stock image has. The
# checksum pins the archive and so its member lib/libatomic.so.1.2.0. The
# library's ABI is stable, so this pin does not move with BROWSER_NODE_VERSION.
BROWSER_NODE_LIBATOMIC_URL_LINUX_X64="https://github.com/JuliaBinaryWrappers/CompilerSupportLibraries_jll.jl/releases/download/CompilerSupportLibraries-v1.5.8%2B0/CompilerSupportLibraries.v1.5.8.x86_64-linux-gnu-libgfortran5.tar.gz"
BROWSER_NODE_LIBATOMIC_SHA_LINUX_X64="3ca5094dccdab7cdc190a8d429922dcf26587888197d39fd72a241bca0820433"
BROWSER_NODE_LIBATOMIC_URL_LINUX_ARM64="https://github.com/JuliaBinaryWrappers/CompilerSupportLibraries_jll.jl/releases/download/CompilerSupportLibraries-v1.5.8%2B0/CompilerSupportLibraries.v1.5.8.aarch64-linux-gnu-libgfortran5.tar.gz"
BROWSER_NODE_LIBATOMIC_SHA_LINUX_ARM64="1f53f127e6cf9b339af73f165246c2d51d4f701dbebd17c28ff03470216a62e6"

log() {
    # Single-line status prefix so source and wheel flows render consistently.
    printf '  %-12s %s\n' "$1" "$2"
}

warn_gitleaks_install_failed() {
    local reason="$1"
    echo "WARN: gitleaks install failed ($reason). Pre-commit secret-scanning will be skipped."
    echo "      Fix: re-run this script, or place a gitleaks binary at $TOOLS_DIR/gitleaks"
    echo "      (hashd only runs the copy in its tools dir; a system install is not used)."
    # Protected preparation must stop; standalone installation remains soft.
    [ "${HASHD_TOOLS_REQUIRE_ALL:-0}" != 1 ] || exit 1
}

warn_temporal_install_failed() {
    local reason="$1" server_replaced="${2:-}"
    echo "WARN: temporal install failed ($reason)."
    if [ -n "$server_replaced" ]; then
        echo "      temporal-server in $TOOLS_DIR was replaced, but temporal-sql-tool was not."
    elif [ -x "$TOOLS_DIR/temporal-server" ] && [ -x "$TOOLS_DIR/temporal-sql-tool" ]; then
        echo "      The installed temporal-server/temporal-sql-tool in $TOOLS_DIR are unchanged."
    else
        echo "      hashd runs its workflows on the temporal sidecar, so it will not start until this succeeds."
    fi
    echo "      Fix: re-run this script, or place temporal-server/temporal-sql-tool"
    echo "      in $TOOLS_DIR (hashd only runs the copies in its tools dir)."
    # Protected preparation must stop; standalone installation remains soft.
    [ "${HASHD_TOOLS_REQUIRE_ALL:-0}" != 1 ] || exit 1
}

warn_ripgrep_install_failed() {
    local reason="$1"
    echo "WARN: ripgrep install failed ($reason)."
    if [ -x "$TOOLS_DIR/rg" ]; then
        echo "      The installed $TOOLS_DIR/rg is unchanged."
    else
        echo "      The mcp__code__rg search tool will fall back to grep, and the grep-hook oracle test will skip its rg rows."
    fi
    echo "      Fix: re-run this script, or place an rg binary at $TOOLS_DIR/rg"
    echo "      (hashd prefers the copy in its tools dir over any system rg)."
    # Protected preparation must stop; standalone installation remains soft.
    [ "${HASHD_TOOLS_REQUIRE_ALL:-0}" != 1 ] || exit 1
}

warn_delta_install_failed() {
    local reason="$1"
    echo "WARN: git-delta install failed ($reason)."
    if [ -x "$TOOLS_DIR/delta" ]; then
        echo "      The installed $TOOLS_DIR/delta is unchanged."
    else
        echo "      TUI diffs will use the built-in renderer."
    fi
    echo "      Fix: re-run this script, or place a delta binary at $TOOLS_DIR/delta"
    echo "      (hashd only runs the copy in its tools dir; a system install is not used)."
    # Protected preparation must stop; standalone installation remains soft.
    [ "${HASHD_TOOLS_REQUIRE_ALL:-0}" != 1 ] || exit 1
}

# First semver in the input. Anchored to the FIRST match: a tool prints its own
# version first and may append build metadata that is itself a semver (e.g.
# `tea --version` ends with "go-sdk: v0.25.1"), which a greedy last-match would
# wrongly read as the tool version.
extract_semver() {
    grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

sha256_file() {
    local file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | cut -d ' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$file" | cut -d ' ' -f1
    else
        return 1
    fi
}

# Each caller owns its staging directory and final binary checks.
download_tool_archive() {
    local warn="$1" url="$2" tmp="$3" asset="$4" expected_sha="$5" max_time="$6"
    shift 6
    if ! curl --fail --silent --location \
        --retry 3 --retry-delay 2 \
        --connect-timeout 10 --max-time "$max_time" \
        "$url" -o "$tmp/$asset" 2>/dev/null; then
        "$warn" "download failed"
        return 1
    fi

    local actual_sha
    if ! actual_sha="$(sha256_file "$tmp/$asset")"; then
        "$warn" "no SHA256 tool available"
        return 1
    fi
    if [ "$actual_sha" != "$expected_sha" ]; then
        "$warn" "checksum mismatch for $asset"
        return 1
    fi

    if ! tar -xzf "$tmp/$asset" -C "$tmp" "$@"; then
        "$warn" "archive extraction failed"
        return 1
    fi
}

install_single_binary() {
    local name="$1" bin="$2" version="$3" url="$4" expected_sha="$5" warn="$6"
    local asset="${url##*/}" tool="${bin##*/}"
    if [ -x "$bin" ]; then
        local installed
        installed="$("$bin" --version 2>/dev/null | extract_semver || true)"
        if [ "$installed" = "$version" ]; then
            log "$name" "$version (ok)"
            return 0
        fi
        log "$name" "replacing stale ${installed:-unknown} with $version"
    fi

    local tmp
    if ! tmp="$(mktemp -d "$TOOLS_DIR/.${tool}.XXXXXX")"; then
        "$warn" "could not stage in $TOOLS_DIR"
        return 0
    fi
    # shellcheck disable=SC2064
    trap "rm -rf $(printf '%q' "$tmp")" RETURN

    download_tool_archive "$warn" "$url" "$tmp" "$asset" "$expected_sha" 120 || return 0
    local extracted
    extracted="$(find "$tmp" -name "$tool" -type f -perm -u+x | head -1)"
    if [ -z "$extracted" ]; then
        extracted="$(find "$tmp" -name "$tool" -type f | head -1)"
    fi
    if [ -z "$extracted" ]; then
        "$warn" "archive did not contain $tool"
        return 0
    fi

    prepare_tool_binary "$warn" "$extracted" "$version" || return 0
    if ! mv -f "$extracted" "$bin"; then
        if [ "$tool" = rg ]; then
            "$warn" "could not install to $bin"
        else
            "$warn" "could not write $bin"
        fi
        return 0
    fi
    if [ "$tool" = rg ]; then
        log "$name" "$version (installed)"
    else
        log "$name" "$version -> $bin"
    fi
}

install_ripgrep() {
    local version="$RIPGREP_VERSION"
    local bin="$TOOLS_DIR/rg"

    local target
    local expected_sha
    case "$OS/$RAW_ARCH" in
        linux/x86_64|linux/amd64)
            target=x86_64-unknown-linux-musl
            expected_sha="4cf9f2741e6c465ffdb7c26f38056a59e2a2544b51f7cc128ef28337eeae4d8e"
            ;;
        linux/aarch64|linux/arm64)
            target=aarch64-unknown-linux-gnu
            expected_sha="c827481c4ff4ea10c9dc7a4022c8de5db34a5737cb74484d62eb94a95841ab2f"
            ;;
        darwin/aarch64|darwin/arm64)
            target=aarch64-apple-darwin
            expected_sha="24ad76777745fbff131c8fbc466742b011f925bfa4fffa2ded6def23b5b937be"
            ;;
        *)
            warn_ripgrep_install_failed "unsupported platform: $OS/$RAW_ARCH"
            return 0
            ;;
    esac

    local asset="ripgrep-${version}-${target}.tar.gz"
    local url="https://github.com/BurntSushi/ripgrep/releases/download/${version}/${asset}"
    install_single_binary "ripgrep" "$bin" "$version" "$url" "$expected_sha" warn_ripgrep_install_failed
}

# harden_darwin_binary: on macOS a freshly-downloaded binary pays a one-time
# Gatekeeper/notarization cost on first exec (and, if unsigned, may be refused
# outright). Strip the quarantine bit and ad-hoc re-sign so the first run is
# cheap and never blocked. Mirrors install_cbm below. codesign/xattr are
# macOS base tools; tolerate failures rather than fail the install over a
# hardening nicety.
harden_darwin_binary() {
    [ "$OS" = darwin ] || return 0
    local bin="$1"
    xattr -d com.apple.quarantine "$bin" 2>/dev/null || true
    codesign --remove-signature "$bin" 2>/dev/null || true
    codesign --sign - --force "$bin" 2>/dev/null || true
}

# warm_tool: run a tool once so its expensive first-launch cost (macOS Gatekeeper
# assessment / dyld closure build) is paid here at install time, not later on a
# latency-budgeted probe like `hashd doctor` -- which would SIGKILL a cold exec
# mid-assessment and then re-time-out on every run. Output and exit code are
# discarded; this is a warm-up, not a gate.
warm_tool() {
    "$@" >/dev/null 2>&1 || true
}

# prepare_tool_binary <warn-fn> <path> [version]: readies a binary extracted into a download
# directory under $TOOLS_DIR to replace an installed one: executable, hardened and, given a
# version, run for it -- the run doubles as the warm-up (install_gitleaks says more). The caller
# moves every binary it replaces over the installed one with mv -f only once all are ready, so a
# failure leaves the installed ones in place; the same-filesystem rename gives a fresh inode. On
# failure it calls the warn function with the reason and returns 1.
prepare_tool_binary() {
    local warn="$1" bin="$2" version="${3:-}"
    if ! chmod 755 "$bin"; then
        "$warn" "could not make $(basename "$bin") executable"
        return 1
    fi
    harden_darwin_binary "$bin"
    [ -n "$version" ] || return 0
    local got
    # A nonzero exit fails the check even when the right version was printed (pipefail).
    got="$("$bin" --version 2>/dev/null | extract_semver)" || got=""
    if [ "$got" != "$version" ]; then
        "$warn" "version check of $(basename "$bin") returned '${got:-nothing}', expected $version"
        return 1
    fi
}

# ---------------------------------------------------------------------
# gitleaks -- secret scanner used by `hashd project add` and the pre-commit
# hook. Version pinned; bumps go in a dedicated PR.
# ---------------------------------------------------------------------
install_temporal() {
    local version="$TEMPORAL_VERSION"
    local server_bin="$TOOLS_DIR/temporal-server"
    local sql_bin="$TOOLS_DIR/temporal-sql-tool"

    local target
    local expected_sha
    case "$OS/$RAW_ARCH" in
        linux/x86_64|linux/amd64)
            target=linux_amd64
            expected_sha="fd61bf956f25bd1659df596a536f271c4da01c01787ae183e5752b2d0bf02cab"
            ;;
        linux/aarch64|linux/arm64)
            target=linux_arm64
            expected_sha="16784e4bf062aae31ae2967dea2da10c663fb1fd642536f0789174e44a5d71b8"
            ;;
        darwin/x86_64|darwin/amd64)
            target=darwin_amd64
            expected_sha="6947cde0c2b03f34bc83c1cd37d6c4e96e1be3517064238ee3acaba4fa0d3182"
            ;;
        darwin/aarch64|darwin/arm64)
            target=darwin_arm64
            expected_sha="78f1718693324750312ab7c84ce52813cc4799103564981e201ba4827ba64bd1"
            ;;
        *)
            warn_temporal_install_failed "unsupported platform: $OS/$RAW_ARCH"
            return 0
            ;;
    esac

    if [ -x "$server_bin" ] && [ -x "$sql_bin" ]; then
        local installed
        installed="$("$server_bin" --version 2>/dev/null | extract_semver || true)"
        if [ "$installed" = "$version" ]; then
            log "temporal" "$version (ok)"
            return 0
        fi
        log "temporal" "replacing stale ${installed:-unknown} with $version"
    fi

    local asset="temporal_${version}_${target}.tar.gz"
    local url="https://github.com/temporalio/temporal/releases/download/v${version}/${asset}"
    local tmp
    if ! tmp="$(mktemp -d "$TOOLS_DIR/.temporal.XXXXXX")"; then
        warn_temporal_install_failed "could not stage in $TOOLS_DIR"
        return 0
    fi
    # shellcheck disable=SC2064
    trap "rm -rf $(printf '%q' "$tmp")" RETURN

    download_tool_archive warn_temporal_install_failed "$url" "$tmp" "$asset" "$expected_sha" 300 || return 0

    local server_new sql_new
    server_new="$(find "$tmp" -name temporal-server -type f | head -1)"
    sql_new="$(find "$tmp" -name temporal-sql-tool -type f | head -1)"
    if [ -z "$server_new" ] || [ -z "$sql_new" ]; then
        warn_temporal_install_failed "$([ -n "$server_new" ] && echo temporal-sql-tool || echo temporal-server) missing from $asset"
        return 0
    fi
    prepare_tool_binary warn_temporal_install_failed "$server_new" "$version" || return 0
    prepare_tool_binary warn_temporal_install_failed "$sql_new" || return 0
    if ! mv -f "$server_new" "$server_bin"; then
        warn_temporal_install_failed "could not install to $server_bin"
        return 0
    fi
    if ! mv -f "$sql_new" "$sql_bin"; then
        warn_temporal_install_failed "could not install to $sql_bin" server_replaced
        return 0
    fi
    log "temporal" "$version -> $server_bin"
}

# gitleaks_release_url: where this install takes hashd's gitleaks archives from: the release the
# installer installs, or the latest release for an install that has none.
gitleaks_release_url() {
    if [ -n "${HASHD_RELEASE_TAG:-}" ]; then
        printf '%s/download/%s' "$GITLEAKS_RELEASES" "$HASHD_RELEASE_TAG"
    else
        printf '%s/latest/download' "$GITLEAKS_RELEASES"
    fi
}

install_gitleaks() {
    local version="$GITLEAKS_VERSION"
    local bin="$TOOLS_DIR/gitleaks"
    # Records the archive the installed binary came from. Upstream's binary of the same version
    # reports the same version, and macOS re-signing below changes the binary's bytes, so neither
    # the version nor the binary's checksum can tell hashd's build apart once it is installed.
    local identity="$TOOLS_DIR/.gitleaks-identity"

    local asset archive_sha binary_sha
    case "$OS/$RAW_ARCH" in
        linux/x86_64|linux/amd64)
            asset="gitleaks_${version}_linux_x64.tar.gz"
            archive_sha="$GITLEAKS_SHA_LINUX_X64"
            binary_sha="$GITLEAKS_BINARY_SHA_LINUX_X64"
            ;;
        linux/aarch64|linux/arm64)
            asset="gitleaks_${version}_linux_arm64.tar.gz"
            archive_sha="$GITLEAKS_SHA_LINUX_ARM64"
            binary_sha="$GITLEAKS_BINARY_SHA_LINUX_ARM64"
            ;;
        darwin/x86_64|darwin/amd64)
            asset="gitleaks_${version}_darwin_x64.tar.gz"
            archive_sha="$GITLEAKS_SHA_DARWIN_X64"
            binary_sha="$GITLEAKS_BINARY_SHA_DARWIN_X64"
            ;;
        darwin/aarch64|darwin/arm64)
            asset="gitleaks_${version}_darwin_arm64.tar.gz"
            archive_sha="$GITLEAKS_SHA_DARWIN_ARM64"
            binary_sha="$GITLEAKS_BINARY_SHA_DARWIN_ARM64"
            ;;
        *)
            warn_gitleaks_install_failed "unsupported platform: $OS/$RAW_ARCH"
            return 0
            ;;
    esac

    # `gitleaks version` prints e.g. "v8.30.1" or "8.30.1" depending on build; accept both.
    if [ -x "$bin" ] && [ "$(cat "$identity" 2>/dev/null || true)" = "$archive_sha" ] &&
        [ "$("$bin" version 2>/dev/null | tr -d 'v' | head -1 || true)" = "$version" ]; then
        log "gitleaks" "$version (ok)"
        return 0
    fi

    local tmp
    tmp="$(mktemp -d)"
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp'" RETURN

    download_tool_archive warn_gitleaks_install_failed "$(gitleaks_release_url)/$asset" "$tmp" "$asset" "$archive_sha" 120 gitleaks || return 0
    if [ "$(sha256_file "$tmp/gitleaks")" != "$binary_sha" ]; then
        warn_gitleaks_install_failed "checksum mismatch for the gitleaks binary in $asset"
        return 0
    fi

    # Staged beside the installed binary and moved over it only once it has run, so a failed
    # install leaves the installed one in place, and the rename gives it a fresh inode (macOS
    # caches a code signature by vnode; install_cbm says more).
    local staged
    if ! staged="$(mktemp "$TOOLS_DIR/.gitleaks.XXXXXX")"; then
        warn_gitleaks_install_failed "could not stage in $TOOLS_DIR"
        return 0
    fi
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp' '$staged'" RETURN
    if ! cp "$tmp/gitleaks" "$staged" || ! chmod 755 "$staged"; then
        warn_gitleaks_install_failed "could not write $staged"
        return 0
    fi
    harden_darwin_binary "$staged"
    # The version check doubles as the warm-up run: without it, the first exec would be hashd
    # doctor's -- cold, and killed by the per-probe timeout.
    local staged_version
    staged_version="$("$staged" version 2>/dev/null | tr -d 'v' | head -1 || true)"
    if [ "$staged_version" != "$version" ]; then
        warn_gitleaks_install_failed "version check returned '${staged_version:-nothing}', expected $version"
        return 0
    fi
    if ! mv -f "$staged" "$bin"; then
        warn_gitleaks_install_failed "could not write $bin"
        return 0
    fi
    if ! printf '%s\n' "$archive_sha" > "$identity"; then
        warn_gitleaks_install_failed "could not write $identity"
        return 0
    fi

    log "gitleaks" "$version (built with $GITLEAKS_BUILD_GO) -> $bin"
}

# ---------------------------------------------------------------------
# git-delta -- optional client-side formatter for TUI diffs. It formats
# REST-fetched diff text only; it does not read repositories or mutate state.
# Version pinned; bumps go in a dedicated PR.
# ---------------------------------------------------------------------
install_delta() {
    local version="$DELTA_VERSION"
    local bin="$TOOLS_DIR/delta"

    local target
    local expected_sha
    case "$OS/$RAW_ARCH" in
        linux/x86_64|linux/amd64)
            target=x86_64-unknown-linux-gnu
            expected_sha="8e695c5f586a8c53d6c3b01be0b4a422ed218bfed2a56191caebe373a1c18ab2"
            ;;
        linux/aarch64|linux/arm64)
            target=aarch64-unknown-linux-gnu
            expected_sha="0bfce159a5cddd5feb3d6db4a616d883ff51253ce08ac7ec11cb1d208cfaab9e"
            ;;
        darwin/aarch64|darwin/arm64)
            target=aarch64-apple-darwin
            expected_sha="9be36612a5a13e9e386dc498fb8e50dc87c72ee42b63db0ea05b32f99a72a69a"
            ;;
        *)
            warn_delta_install_failed "unsupported platform: $OS/$RAW_ARCH"
            return 0
            ;;
    esac

    local asset="delta-${version}-${target}.tar.gz"
    local url="https://github.com/dandavison/delta/releases/download/${version}/${asset}"
    install_single_binary "git-delta" "$bin" "$version" "$url" "$expected_sha" warn_delta_install_failed
}


# ---------------------------------------------------------------------
# codebase-memory-mcp (cbm) -- the pinned artifact in vendor/cbm.lock.
# A full install uses the shared tools directory, which copied runner binaries
# resolve too. Wheel installs verify the embedded copy in HASHD_PACKAGE_BIN_DIR.
# The explicit cbm subcommand retains per-checkout/platform staging by default
# for source builds and accepts --dest for release packaging.

# ---------------------------------------------------------------------

cbm_die() {
    echo "ERROR: $*" >&2
    exit 1
}

cbm_verify_sha256() {
    local file="$1"
    local expected="$2"
    local actual

    if command -v sha256sum >/dev/null 2>&1; then
        echo "${expected}  ${file}" | sha256sum -c -
        return
    fi
    if command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "$file" | awk '{print $1}')"
        [[ "$actual" == "$expected" ]] || cbm_die "SHA-256 mismatch for $file: expected $expected, got $actual"
        return
    fi

    cbm_die "sha256sum or shasum is required"
}

cbm_detect_host_platform() {
    local os arch
    os="$(uname -s | tr '[:upper:]' '[:lower:]')"
    arch="$(uname -m | tr '[:upper:]' '[:lower:]')"

    case "$os" in
        linux*) os="linux" ;;
        darwin*) os="darwin" ;;
        msys*|mingw*|cygwin*) os="windows" ;;
        *) return 1 ;;
    esac

    case "$arch" in
        x86_64|amd64) arch="amd64" ;;
        aarch64|arm64) arch="arm64" ;;
        *) return 1 ;;
    esac

    printf '%s-%s\n' "$os" "$arch"
}

# install_cbm [--platform P] [--dest PATH] [--verify-attestation]
install_cbm() {
    local platform=""
    local dest=""
    local verify_attestation=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --platform)
                [[ -n "${2:-}" ]] || cbm_die "missing value for --platform"
                platform="$2"
                shift 2
                ;;
            --dest)
                [[ -n "${2:-}" ]] || cbm_die "missing value for --dest"
                dest="$2"
                shift 2
                ;;
            --verify-attestation)
                verify_attestation=1
                shift
                ;;
            *)
                cbm_die "unknown cbm argument: $1"
                ;;
        esac
    done

    local script_dir repo_root lock_path
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    repo_root="$(cd "$script_dir/.." && pwd)"
    lock_path="$repo_root/vendor/cbm.lock"
    [[ -f "$lock_path" ]] || cbm_die "missing $lock_path"

    if [[ -z "$platform" ]]; then
        platform="$(cbm_detect_host_platform)" || cbm_die "unsupported host for cbm platform resolution: $(uname -s)/$(uname -m)"
    fi
    if [[ -z "$dest" ]]; then
        local suffix=""
        if [[ "$platform" == windows-* ]]; then
            suffix=".exe"
        fi
        dest="$repo_root/.cache/cbm/$platform/codebase-memory-mcp$suffix"
    fi

    local metadata version url sha256 attestation_repo binary_sha256 archive_name
    metadata="$(
        python3 - "$lock_path" "$platform" <<'PY'
import json
import sys
from pathlib import Path

lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
platform = sys.argv[2]
try:
    entry = lock["platforms"][platform]
except KeyError:
    known = ", ".join(sorted(lock.get("platforms", {})))
    raise SystemExit(f"unknown platform {platform!r}; known: {known}")

print(lock["version"])
print(entry["url"])
print(entry["sha256"])
print(entry.get("attestation_repo", "DeusData/codebase-memory-mcp"))
print(entry.get("binary_sha256", ""))
PY
    )"
    version="$(sed -n '1p' <<< "$metadata")"
    url="$(sed -n '2p' <<< "$metadata")"
    sha256="$(sed -n '3p' <<< "$metadata")"
    # An archive hashd builds from vendor/cbm-hashd.patch is attested by the
    # mirror that built it, and reports the upstream version it was built
    # from: its entry names that repository and the checksum of the binary.
    attestation_repo="$(sed -n '4p' <<< "$metadata")"
    binary_sha256="$(sed -n '5p' <<< "$metadata")"
    archive_name="$(basename "$url")"

    # Already at the pinned version -- nothing to do. gitleaks/delta/temporal
    # all no-op like this; without it every caller re-downloads the archive,
    # and each fetch is another chance to hard-exit on a blip or burn GitHub
    # rate limit.
    #
    # NOT taken under --verify-attestation: that flag's whole job is to prove
    # the artifact's provenance, and the proof lives in the archive we would be
    # skipping. A version string self-reported by the binary on disk is not
    # evidence of anything -- the release pipeline (dist/build_wheel.sh) passes
    # this flag, so a warm cache must never be able to stand in for a real
    # `gh attestation verify`.
    #
    # Where the pin names the binary's checksum the installed file must match
    # it too: a patched build and upstream's report the same version.
    local identity="$dest.sha256" installed_version
    if [[ "$verify_attestation" -eq 0 && -x "$dest" ]] &&
        installed_version="$("$dest" --version 2>/dev/null | awk '{print $2}')" &&
        [[ "$installed_version" == "${version#v}" ]]; then
        local matches=0
        if [[ -z "$binary_sha256" ]] || (cbm_verify_sha256 "$dest" "$binary_sha256") >/dev/null 2>&1; then
            matches=1
        elif [[ "$platform" == darwin-* && -f "$identity" ]]; then
            # Like gitleaks' installed identity, this is written only after
            # checking the release pin. Also check the signed bytes: signing
            # an arbitrary same-version binary must not establish its identity.
            # The wheel carries this record beside the executable.
            local recorded_platform recorded_archive recorded_binary recorded_signed
            read -r recorded_platform recorded_archive recorded_binary recorded_signed < "$identity"
            if [[ "$recorded_platform" == "$platform" && "$recorded_archive" == "$sha256" && "$recorded_binary" == "$binary_sha256" ]] &&
                (cbm_verify_sha256 "$dest" "$recorded_signed") >/dev/null 2>&1; then
                matches=1
            fi
        fi
        if [[ "$matches" -eq 1 ]]; then
            echo "cbm ${version#v} already installed at $dest"
            return 0
        fi
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d /tmp/hashd-cbm-fetch.XXXXXX)"
    # EXIT, not RETURN: cbm_die exits and a set -e abort (a failed curl,
    # a checksum mismatch) never returns, so a RETURN trap would leak
    # the temp dir on exactly the failure paths. The script exits right
    # after install_cbm in every call path, so cleaning at exit is
    # equivalent for the success case.
    # Expand tmp_dir now, not at trap time, quoted for any path:
    # shellcheck disable=SC2064
    trap "rm -rf $(printf '%q' "$tmp_dir")" EXIT

    local archive="$tmp_dir/$archive_name"
    echo "Fetching cbm $version for $platform"
    curl -fL --retry 3 --retry-delay 2 -o "$archive" "$url"

    cbm_verify_sha256 "$archive" "$sha256"

    if [[ "$verify_attestation" -eq 1 ]]; then
        command -v gh >/dev/null 2>&1 || cbm_die "gh is required for --verify-attestation"
        gh attestation verify "$archive" --repo "$attestation_repo" >/dev/null
    fi

    local extract_dir="$tmp_dir/extract"
    mkdir -p "$extract_dir"
    local binary
    case "$archive_name" in
        *.tar.gz)
            tar -xzf "$archive" -C "$extract_dir"
            binary="$extract_dir/codebase-memory-mcp"
            ;;
        *.zip)
            unzip -q "$archive" -d "$extract_dir"
            binary="$extract_dir/codebase-memory-mcp.exe"
            ;;
        *)
            cbm_die "unsupported cbm archive type: $archive_name"
            ;;
    esac

    [[ -f "$binary" ]] || cbm_die "archive did not contain expected cbm binary"
    [[ -z "$binary_sha256" ]] || cbm_verify_sha256 "$binary" "$binary_sha256"
    mkdir -p "$(dirname "$dest")"
    # The new binary is staged beside the old one and replaces it only once it
    # has run: a binary this host cannot run (a CPU it was not built for, a
    # damaged file) fails the install and leaves the installed one in place.
    # The rename also gives "$dest" a FRESH inode. macOS caches a Mach-O's code
    # signature by vnode and does not flush it when the file is rewritten in
    # place, so a stale cache could otherwise keep an old/invalid signature and a
    # correct re-sign below would silently not take effect.
    # Each attempt stages under its own name, in dest's directory so the rename
    # stays on one filesystem: installers running at once into one tools dir
    # never touch each other's staged file, and each removes only its own.
    local staged
    staged="$(mktemp "$(dirname "$dest")/.$(basename "$dest").XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf $(printf '%q' "$tmp_dir") $(printf '%q' "$staged") $(printf '%q' "$staged.sha256")" EXIT
    cp "$binary" "$staged"
    chmod 755 "$staged"

    # macOS (especially Apple Silicon) SIGKILLs any binary whose code signature is
    # invalid or merely linker-signed, and cbm ships such darwin binaries (its own
    # installer ad-hoc force-signs them; we bypass that installer, so we must too).
    # Integrity is already verified by the sha256 check above. A plain re-sign is
    # skipped/blocked by the existing linker signature, so remove it then force an
    # ad-hoc sign. Signing happens before the first execution below, so the kernel
    # never caches a bad signature for this inode. codesign/xattr are macOS base
    # tools; failures are tolerated so a stripped-down host degrades to prior
    # behavior, not aborts.
    if [[ "$platform" == darwin-* ]]; then
        xattr -d com.apple.quarantine "$staged" 2>/dev/null || true
        codesign --remove-signature "$staged" 2>/dev/null || true
        # A stable identifier keeps repairs of this pin byte-identical despite
        # random staging names. Overlapping binary/identity renames can then
        # finish in either order without leaving a mismatched pair.
        codesign --sign - --force --identifier codebase-memory-mcp --timestamp=none "$staged" 2>/dev/null || true
    fi

    local host_platform
    host_platform="$(cbm_detect_host_platform || true)"
    if [[ -n "$host_platform" && "$platform" == "$host_platform" && "$platform" != windows-* ]]; then
        local actual expected
        # A binary that cannot run fails the pipeline; it gets the same report.
        actual="$("$staged" --version 2>/dev/null | awk '{print $2}')" || actual=""
        expected="${version#v}"
        [[ "$actual" == "$expected" ]] || cbm_die "cbm version mismatch: expected $expected, got ${actual:-no version (it did not run)}; the installed binary at $dest is unchanged"
    fi
    if [[ "$platform" == darwin-* && -n "$binary_sha256" ]]; then
        local signed_sha256
        signed_sha256="$(sha256_file "$staged")" || cbm_die "could not checksum signed cbm at $staged"
        printf '%s %s %s %s\n' "$platform" "$sha256" "$binary_sha256" "$signed_sha256" > "$staged.sha256"
    fi
    mv -f "$staged" "$dest"
    if [[ -f "$staged.sha256" ]]; then
        mv -f "$staged.sha256" "$identity"
    fi

    log "cbm" "$version -> $dest"
}

# ---------------------------------------------------------------------
# Forge CLIs (gh / glab / bkt / tea)
#
# Vendored into TOOLS_DIR alongside gitleaks/delta. hashd runs only its own
# copies, by absolute path, so a system install is never consulted or
# substituted.
#
# Fetch failures (404, rate limit, no network) are LOUD BUT SOFT, like every
# other leg: a project only needs its own forge's CLI, so a gh outage must not
# sink an otherwise good install. This matters more than it looks -- setup.sh
# aborts the source install when this script exits non-zero, so an `exit` on a
# rate-limited download would take the whole install down with it.
#
# A checksum failure is the exception and fails closed -- see
# verify_forge_checksum. Soft is for "could not get it", not for "got something
# that is not what upstream published".
# ---------------------------------------------------------------------

forge_display_name() {
    case "$1" in
        gh) echo "GitHub" ;;
        glab) echo "GitLab" ;;
        bkt) echo "Bitbucket" ;;
        tea) echo "Gitea" ;;
        *) echo "$1" ;;
    esac
}

forge_pinned_version() {
    case "$1" in
        gh) echo "$GH_VERSION" ;;
        glab) echo "$GLAB_VERSION" ;;
        bkt) echo "$BKT_VERSION" ;;
        tea) echo "$TEA_VERSION" ;;
        *) return 1 ;;
    esac
}

forge_binary_version() {
    "$1" --version 2>/dev/null | extract_semver || true
}

# forge_asset_name <name> <version> <os:linux|darwin> <raw arch>
forge_asset_name() {
    local name="$1" version="$2" os="$3" machine="$4" arch

    case "$name" in
        gh)
            case "$machine" in
                x86_64|amd64) arch="amd64" ;;
                aarch64|arm64) arch="arm64" ;;
                *) return 1 ;;
            esac
            if [ "$os" = "darwin" ]; then
                echo "gh_${version}_macOS_${arch}.zip"
            else
                echo "gh_${version}_linux_${arch}.tar.gz"
            fi
            ;;
        glab)
            case "$machine" in
                x86_64|amd64) arch="amd64" ;;
                aarch64|arm64) arch="arm64" ;;
                *) return 1 ;;
            esac
            echo "glab_${version}_${os}_${arch}.tar.gz"
            ;;
        bkt)
            case "$machine" in
                x86_64|amd64) arch="x86_64" ;;
                aarch64|arm64) arch="arm64" ;;
                *) return 1 ;;
            esac
            echo "bkt_${version}_${os}_${arch}.tar.gz"
            ;;
        tea)
            case "$machine" in
                x86_64|amd64) arch="amd64" ;;
                aarch64|arm64) arch="arm64" ;;
                *) return 1 ;;
            esac
            echo "tea-${version}-${os}-${arch}"
            ;;
        *) return 1 ;;
    esac
}

forge_download_base_url() {
    case "$1" in
        gh) echo "https://github.com/cli/cli/releases/download/v${2}" ;;
        glab) echo "https://gitlab.com/gitlab-org/cli/-/releases/v${2}/downloads" ;;
        bkt) echo "https://github.com/avivsinai/bitbucket-cli/releases/download/v${2}" ;;
        tea) echo "https://dl.gitea.com/tea/${2}" ;;
        *) return 1 ;;
    esac
}

forge_checksums_name() {
    case "$1" in
        gh) echo "gh_${2}_checksums.txt" ;;
        glab|bkt|tea) echo "checksums.txt" ;;
        *) return 1 ;;
    esac
}

# verify_forge_checksum <asset path> <checksums path>
#
# FAILS CLOSED, deliberately: a mismatch or a missing entry aborts the whole
# run rather than warning. Unlike a 404 or a rate-limit -- which are soft, and
# handled by the curl callers -- a hash that does not match the publisher's is
# a supply-chain signal, and the right response to "this binary is not what
# upstream says it is" is to stop, not to carry on without it.
verify_forge_checksum() {
    local asset="$1" checksums="$2"
    local asset_name expected actual line_sum line_file

    asset_name="$(basename "$asset")"
    # Look the hash up without awk (minimal images may lack it). The file is
    # `<sha>  <filename>` per line; match the filename exactly.
    expected=""
    while read -r line_sum line_file; do
        if [ "$line_file" = "$asset_name" ]; then
            expected="$line_sum"
            break
        fi
    done < "$checksums"
    if [ -z "$expected" ]; then
        echo "ERROR: No checksum entry found for $asset_name"
        exit 1
    fi

    if ! actual="$(sha256_file "$asset")"; then
        echo "ERROR: sha256sum or shasum is required to verify downloaded forge CLI archives."
        exit 1
    fi
    if [ "$actual" != "$expected" ]; then
        echo "ERROR: SHA256 mismatch for $asset_name"
        echo "  expected: $expected"
        echo "  actual:   $actual"
        exit 1
    fi
}

warn_forge_install_failed() {
    local name="$1" display="$2" reason="$3"
    echo "WARN: ${display} CLI (${name}) install failed (${reason})."
    echo "      ${display} features will not work until this is fixed; other forges are unaffected."
    echo "      Fix: re-run this script, or place a ${name} binary in ${TOOLS_DIR}"
    echo "      (hashd only runs the copies in its tools dir)."
    # Protected preparation must stop; standalone installation remains soft.
    [ "${HASHD_TOOLS_REQUIRE_ALL:-0}" != 1 ] || exit 1
}

# install_forge_cli <name> -- vendors the pinned CLI. Returns non-zero on
# failure; the caller warns and continues.
install_forge_cli() {
    local name="$1"
    local version display asset_name base_url checksums_name tmp extract_dir found installed staged

    version="$(forge_pinned_version "$name")" || return 1
    display="$(forge_display_name "$name")"

    # Skip only when OUR copy already matches the pin. The system PATH is
    # deliberately not consulted -- hashd runs the bundled path regardless.
    if [ -x "$TOOLS_DIR/$name" ] && [ "$(forge_binary_version "$TOOLS_DIR/$name")" = "$version" ]; then
        log "$name" "$version already installed"
        return 0
    fi

    asset_name="$(forge_asset_name "$name" "$version" "$OS" "$RAW_ARCH")" || {
        echo "  unsupported platform for $name: $OS/$RAW_ARCH" >&2
        return 1
    }
    base_url="$(forge_download_base_url "$name" "$version")" || return 1
    checksums_name="$(forge_checksums_name "$name" "$version")" || return 1

    tmp="$(mktemp -d)" || return 1
    extract_dir="$tmp/extract"
    mkdir -p "$extract_dir"
    # RETURN covers the soft paths; EXIT covers verify_forge_checksum's hard
    # exit, which would otherwise strand the *unverified* download on disk. The
    # EXIT trap is global and each call overwrites the last, which is harmless:
    # by then the previous call's RETURN trap has already removed its dir.
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp'" RETURN EXIT

    # Bounded like every other download here: --retry alone still hangs forever
    # on a black-holed connect or a stalled transfer, and this runs inside
    # setup.sh.
    curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 300 \
        -o "$tmp/$asset_name" "$base_url/$asset_name" || return 1
    curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 10 --max-time 60 \
        -o "$tmp/$checksums_name" "$base_url/$checksums_name" || return 1
    # No `if !` here: this fails closed and exits, it does not return.
    verify_forge_checksum "$tmp/$asset_name" "$tmp/$checksums_name"

    case "$asset_name" in
        *.tar.gz)
            tar -xzf "$tmp/$asset_name" -C "$extract_dir" || return 1
            ;;
        *.zip)
            if ! command -v unzip >/dev/null 2>&1; then
                echo "  unzip is required to extract $asset_name" >&2
                return 1
            fi
            unzip -q "$tmp/$asset_name" -d "$extract_dir" || return 1
            ;;
        tea-*)
            # tea ships a bare binary, not an archive.
            install -m 755 "$tmp/$asset_name" "$extract_dir/$name" || return 1
            ;;
        *)
            echo "  unsupported archive type: $asset_name" >&2
            return 1
            ;;
    esac

    found="$(find "$extract_dir" -name "$name" -type f -perm -u+x | head -1)"
    [ -n "$found" ] || found="$(find "$extract_dir" -name "$name" -type f | head -1)"
    if [ -z "$found" ]; then
        echo "  could not find $name inside $asset_name" >&2
        return 1
    fi

    # Stage, validate, then rename into place. Installing first and checking
    # after would leave a binary that failed its own version check sitting in
    # the tools dir -- and hashd runs only what is in the tools dir. Staging
    # inside TOOLS_DIR (not $tmp) keeps the rename on one filesystem, so it is
    # atomic: a concurrent reader sees the old binary or the new one, never a
    # half-written file, and an existing good copy survives a failed upgrade.
    mkdir -p "$TOOLS_DIR"
    staged="$TOOLS_DIR/.$name.new"
    install -m 755 "$found" "$staged" || return 1

    installed="$(forge_binary_version "$staged")"
    if [ "$installed" != "$version" ]; then
        rm -f "$staged"
        echo "  downloaded $name reports '${installed:-unknown}', expected $version -- not installed" >&2
        return 1
    fi
    mv -f "$staged" "$TOOLS_DIR/$name" || { rm -f "$staged"; return 1; }
    log "$name" "$version -> $TOOLS_DIR/$name"
}

# install_forge_clis installs all four, each independently soft.
install_forge_clis() {
    local name display failures=""
    for name in gh glab bkt tea; do
        display="$(forge_display_name "$name")"
        if ! install_forge_cli "$name"; then
            warn_forge_install_failed "$name" "$display" "see the output above"
            failures="$failures $name"
        fi
    done
    if [ -n "$failures" ]; then
        echo "NOTE: forge CLIs that failed to install:${failures}. \`hashd doctor\` tracks this."
    fi
    return 0
}

# browser_node <root> [args...] runs the browser runtime's Node with its private
# libraries (node/lib-hashd, Linux only) first on the library path. The
# published playwright-cli wrapper (BROWSER_WRAPPER) does the same inline.
browser_node() {
    local root="$1"
    shift
    if [ -d "$root/node/lib-hashd" ]; then
        LD_LIBRARY_PATH="$root/node/lib-hashd${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$root/node/bin/node" "$@"
    else
        "$root/node/bin/node" "$@"
    fi
}

verify_playwright_runtime() (
    local root="$1"
    export PLAYWRIGHT_BROWSERS_PATH="$root/browsers" NO_UPDATE_NOTIFIER=1
    browser_node "$root" "$root/node_modules/@playwright/cli/playwright-cli.js" --version || exit 1
    # Also checks reuse: a CLI version alone does not prove its browser files
    # still exist or that the OS can launch them. No server or network required.
    browser_node "$root" - "$root" <<'BROWSER_SMOKE'
const root = process.argv[2];
const {chromium} = require(root + '/node_modules/playwright');
const timer = setTimeout(() => { console.error('Browser installation smoke timed out'); process.exit(1); }, 30000);
(async () => {
    // With Chromium's sandbox on, as hashd runs it: Playwright launches with
    // it off by default, which would pass on a host that refuses the sandbox.
    const browser = await chromium.launch({headless: true, timeout: 15000, chromiumSandbox: true});
    try {
        const page = await browser.newPage();
        page.setDefaultTimeout(5000);
        await page.goto('data:text/html,<button onclick="this.textContent=\'Ready\'">Check</button>');
        await page.getByRole('button', {name: 'Check'}).click();
        if (await page.getByRole('button').textContent() !== 'Ready') throw new Error('Browser interaction failed');
        if (!(await page.screenshot()).length) throw new Error('Empty screenshot');
    } finally { await browser.close(); }
// The error's message once: Playwright's message already holds its launch
// log, which console.error(error) would print again with this check's stack.
})().then(() => clearTimeout(timer)).catch(error => { console.error(error && error.message ? error.message : String(error)); process.exit(1); });
BROWSER_SMOKE
)

# browser_package_manager: the host's package manager, empty when none is
# recognized. Twin of git_install_hint in dist/install.sh, with the same probe
# order: install-tools.sh is fetched standalone and cannot source install.sh,
# so this is a second copy. TestInstallToolsSHBrowserPackageManagerMatchesGitInstallHint
# keeps the two in step.
browser_package_manager() {
    local manager
    [ "$OS" = linux ] || return 0
    for manager in apt-get dnf pacman zypper apk; do
        if command -v "$manager" >/dev/null 2>&1; then
            echo "$manager"
            return 0
        fi
    done
}

# browser_apt_packages <root> <soname>... prints, one per line, the apt
# package that provides each missing shared library on this host, from the
# pinned Playwright's own library-to-package table (lib2package) for its host
# platform. Playwright keeps that table private: install-deps installs whole
# groups, and its tools group adds xvfb and fonts to every list; its host
# check, the table's one reader, looks for the headless shell where this
# version does not unpack it. The table is a plain object literal in the
# bundle, evaluated alone. Fails, printing nothing, when the bundle's layout
# differs or a library has no entry; the caller then names the libraries and
# leaves their install to the operator.
browser_apt_packages() {
    local root="$1"
    shift
    NO_UPDATE_NOTIFIER=1 browser_node "$root" - "$root" "$@" <<'BROWSER_APT_PACKAGES'
const [root, ...missing] = process.argv.slice(2);
const fs = require('fs'), vm = require('vm');
const bundle = root + '/node_modules/playwright-core/lib/coreBundle.js';
const {hostPlatform} = require(bundle).utils;
const source = fs.readFileSync(bundle, 'utf8');
const start = source.indexOf('"packages/playwright-core/src/server/registry/nativeDeps.ts"() {');
const end = source.indexOf('// packages/playwright-core/src/server/registry/dependencies.ts', start);
const body = start < 0 || end < 0 ? null : /\(\) \{([\s\S]*)\}\s*\}\);\s*$/.exec(source.slice(start, end));
if (!body) process.exit(1);
const table = vm.runInNewContext('var deps;' + body[1] + ';deps', {})[hostPlatform]?.lib2package;
const packages = missing.map(lib => table?.[lib]);
if (!packages.every(Boolean)) process.exit(1);
console.log([...new Set(packages)].join('\n'));
BROWSER_APT_PACKAGES
}

# browser_package_installed <manager> <package> succeeds when the package (on
# rpm, any capability, such as 'libgbm.so.1()(64bit)') is installed. The setup
# command names only what is missing: an install of an installed package
# upgrades it when a newer version is available.
browser_package_installed() {
    case "$1" in
        apt-get) [ "$(dpkg-query -W -f='${db:Status-Status}' "$2" 2>/dev/null)" = installed ] ;;
        dnf|zypper) rpm -q --whatprovides "$2" >/dev/null 2>&1 ;;
        apk) apk info -e "$2" >/dev/null 2>&1 ;;
        pacman) pacman -Q "$2" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

# browser_setup_hint prints the `hashd browser setup` command line that
# installs what check_browser_libraries found missing: sudo, the absolute
# hashd, and HASHD_TOOLS_DIR when the tools dir is not the default. Shell twin
# of config.BrowserSetupCommand (server/internal/config), which doctor shows.
browser_setup_hint() {
    local hashd="${HASHD_PACKAGE_BIN_DIR:+$HASHD_PACKAGE_BIN_DIR/hashd}" tools
    [ -n "$hashd" ] || hashd="$(command -v hashd || echo hashd)"
    tools="$(cd "$TOOLS_DIR" && pwd)"
    if [ "$tools" = "$HOME/.hashd/tools/bin" ]; then
        printf 'sudo %q browser setup\n' "$hashd"
    else
        printf 'sudo HASHD_TOOLS_DIR=%q %q browser setup\n' "$tools" "$hashd"
    fi
}

# Fails, without launching the browser, when the downloaded headless shell
# links against shared libraries this host lacks, and names the libraries.
# On a recognized package manager it also sets browser_setup_command, the one
# root-form command (no sudo; `hashd browser setup` runs it as root) that
# installs them and, when fc-list is missing or lists no font, a font so pages
# render text. A missing font alone does not fail: the command is set and
# recorded with a successful outcome.
# On apt each library's package comes from the pinned Playwright's own table
# (browser_apt_packages): Ubuntu 24.04 renamed several libraries with a t64
# suffix, and a plain list fails there. The command refreshes the lists first,
# since nothing has checked them. dnf, zypper and apk install by soname;
# pacman finds each library's package in its file database, synced first.
# Packages already installed are left out (browser_package_installed). A check
# that cannot run fails too, so the smoke never stands in for it, except with
# a second argument, started: the browser has already started, so without ldd
# only the font is checked.
check_browser_libraries() {
    local root="$1" started="${2:-}" binary report reports="" evidence="" missing="" lib manager out packages="" command="" font=""
    if ! command -v ldd >/dev/null 2>&1; then
        if [ -z "$started" ]; then
            browser_failure="the browser's shared libraries could not be checked: ldd is not installed"
            echo "Cannot check the browser's shared libraries: ldd is not installed." >&2
            echo "It ships with the system C library tools; install them with your system package manager, then re-run the installer." >&2
            return 1
        fi
    else
        for binary in "$root"/browsers/chromium_headless_shell-*/chrome-headless-shell-*/chrome-headless-shell; do
            [ -f "$binary" ] || continue
            # ldd exits 0 when it lists missing libraries and non-zero only when it
            # cannot inspect the file.
            if ! report="$(ldd "$binary" 2>&1)"; then
                browser_failure="the browser's shared libraries could not be checked: ldd could not inspect $binary"
                echo "Cannot check the browser's shared libraries: ldd could not inspect $binary:" >&2
                printf '%s\n' "$report" >&2
                return 1
            fi
            reports="$reports$report"$'\n'
            # The raw report under its own invocation, for the record's output.
            evidence="$evidence\$ ldd $(printf '%q' "$binary")"$'\n'"$report"$'\n'
        done
        if [ -z "$reports" ]; then
            browser_failure="the browser's shared libraries could not be checked: the download has no headless shell under $root/browsers"
            echo "Cannot check the browser's shared libraries: the download has no headless shell under $root/browsers." >&2
            return 1
        fi
        missing="$(printf '%s' "$reports" | awk '$2 == "=>" && $3 == "not" && $4 == "found" { print $1 }' | sort -u)"
    fi
    manager="$(browser_package_manager)"
    if ! command -v fc-list >/dev/null 2>&1 || [ -z "$(fc-list 2>/dev/null)" ]; then
        case "$manager" in
            apt-get) font=fonts-dejavu-core ;;
            dnf) font=dejavu-sans-fonts ;;
            zypper) font=dejavu-fonts ;;
            apk) font=font-dejavu ;;
            pacman) font=ttf-dejavu ;;
        esac
        [ -z "$font" ] || ! browser_package_installed "$manager" "$font" || font=""
    fi
    if [ -n "$missing" ]; then
        case "$manager" in
            apt-get)
                # shellcheck disable=SC2086 # one argument per library
                out="$(browser_apt_packages "$root" $missing 2>/dev/null)" || out=""
                for lib in $out; do
                    [[ "$lib" =~ ^[a-z0-9][a-z0-9+.-]+$ ]] || { packages=""; break; }
                    browser_package_installed apt-get "$lib" || packages="$packages $lib"
                done
                ;;
            dnf|zypper|apk|pacman)
                for lib in $missing; do
                    [[ "$lib" =~ ^[A-Za-z0-9_+-][A-Za-z0-9_+.-]*\.so(\.[0-9]+)*$ ]] || { packages=""; break; }
                    case "$manager" in
                        apk) packages="$packages so:$lib" ;;
                        pacman) packages="$packages usr/lib/$lib" ;;
                        *) browser_package_installed "$manager" "$lib()(64bit)" || packages="$packages '$lib()(64bit)'" ;;
                    esac
                done
                ;;
        esac
    fi
    if [ -n "$packages" ] || [ -n "$font" ]; then
        case "$manager" in
            apk) command="apk add${font:+ $font}$packages" ;;
            pacman)
                command="pacman -S --needed --noconfirm${font:+ $font}"
                [ -z "$packages" ] || command="pacman -Fy && $command \$(pacman -Fq$packages)"
                ;;
            # --no-upgrade: a package installed meanwhile stays at its version.
            apt-get) command="apt-get update && apt-get install -y --no-upgrade$packages${font:+ $font}" ;;
            *) command="$manager install -y$packages${font:+ $font}" ;;
        esac
    fi
    browser_setup_command="$command"
    if [ -z "$missing" ]; then
        if [ -n "$font" ]; then
            echo "This host has no font for the browser to render page text with. \`hashd browser setup\` installs one." >&2
            browser_setup_hint_line >&2
        fi
        return 0
    fi
    browser_kind=libraries
    browser_output="${evidence%$'\n'}"
    browser_failure="the browser cannot start: this host is missing these shared libraries: $(printf '%s\n' "$missing" | paste -sd ' ' -)"
    browser_root_failure
    echo "The browser cannot start: this host is missing these shared libraries:" >&2
    printf '  %s\n' $missing >&2
    if [ "$browser_kind" = root ]; then
        echo "${browser_failure#the browser cannot start: }" >&2
    elif [ -n "$packages" ]; then
        # The command comes from whoever reports this attempt: its record may
        # not be the tools dir's by then (install_browser_runtime).
        echo "\`hashd browser setup\` installs them; then re-run the installer." >&2
    else
        echo "Install them with your system package manager, then re-run the installer." >&2
    fi
    return 1
}

# browser_root_failure: when this runs as root, the browser cannot start
# whatever else is wrong, since Chromium does not start its sandbox for root
# and hashd never turns it off. `hashd browser setup` cannot change that, so
# this reason replaces the libraries or sandbox one, whose remedy is setup.
browser_root_failure() {
    [ "$(id -u)" = 0 ] || return 0
    browser_kind=root
    browser_failure="the browser cannot start: hashd is running as root, and the browser's sandbox does not start for root; run hashd as an ordinary user"
}

# browser_smoke <root> [quiet] runs the sandbox-on smoke
# (verify_playwright_runtime), printing its output. On failure it keeps that
# output in browser_output, for the record, and names the kind of start
# failure, if any (browser_smoke_failure). A named kind is reported by its
# reason and next step, so the browser's own output is printed only when no
# kind is named, and not at all with quiet, whose caller goes on to name it
# or to try a fresh download.
browser_smoke() {
    if browser_output="$(verify_playwright_runtime "$1" 2>&1)"; then
        printf '%s\n' "$browser_output"
        browser_output=
        return 0
    fi
    browser_smoke_failure
    [ -n "$browser_kind" ] || [ "${2:-}" = quiet ] || printf '%s\n' "$browser_output" >&2
    return 1
}

# BROWSER_USERNS_SYSCTL reads 1 where AppArmor restricts unprivileged user
# namespaces. Shell twin of config.AppArmorUsernsSysctl.
BROWSER_USERNS_SYSCTL="/proc/sys/kernel/apparmor_restrict_unprivileged_userns"

# browser_smoke_failure names why the smoke's sandbox-on start failed, from
# browser_output: root, AppArmor refusing the sandbox (kind sandbox, which
# `hashd browser setup` lifts), the system refusing it otherwise (kind
# sandbox_refused, which setup cannot lift), or none of these (no kind).
browser_smoke_failure() {
    case "$browser_output" in
        *"No usable sandbox"*)
            browser_kind=sandbox_refused
            browser_failure="the browser cannot start: the system refused its sandbox (No usable sandbox)"
            if [ "$(cat "$BROWSER_USERNS_SYSCTL" 2>/dev/null)" = 1 ]; then
                browser_kind=sandbox
                browser_failure="$browser_failure; this host allows the sandbox's user namespace only for programs with an AppArmor profile"
            fi
            ;;
    esac
    browser_root_failure
}

# The outcome of the last browser install attempt, read by `hashd doctor` (config.ReadBrowserInstallStatus). One key=value
# per line: outcome (succeeded or failed); for a failure, the reason naming
# the step that failed, and, when the installed browser cannot start, its
# kind (libraries, sandbox, sandbox_refused or root: what dist/install.sh
# stops on, offering setup for libraries and sandbox)
# and the failing command's output (output: backslashes doubled and newlines
# written as \n, so printf %b reads it back); and, on either outcome, wherever
# check_browser_libraries named one, the root-form command (no sudo) that
# installs the shared libraries and the font the host lacks, which
# `hashd browser setup` runs as root. The name must not
# match .playwright.* or .playwright-link.*, the staging files a failed install
# may not leave behind.
BROWSER_INSTALL_STATUS=".browser-install-status"

# write_browser_install_status <outcome> [reason] [command] [kind] [output] replaces the record
# in one rename, so a reader sees the previous record or this one, never half.
# Each writer stages its own file: installers may run concurrently, and a
# shared staging name would let one truncate or rename another's record. The
# last attempt to finish owns the record, so an installer that must report its
# own attempt names a private file in HASHD_BROWSER_INSTALL_RESULT, which gets
# a copy of this attempt's record (dist/install.sh does).
write_browser_install_status() {
    local file="${HASHD_BROWSER_PREPARE_DIR:-$TOOLS_DIR}/$BROWSER_INSTALL_STATUS" reason="${2:-}" command="${3:-}" kind="${4:-}" output="${5:-}" nl=$'\n' staged
    output="${output//\\/\\\\}"
    output="${output//$nl/\\n}"
    if ! staged="$(mktemp "$file.XXXXXX")"; then
        echo "Could not record the browser install outcome in $file" >&2
        return 1
    fi
    if ! {
        printf 'outcome=%s\n' "$1"
        # One line per value: a newline would start a new key.
        [ -z "$reason" ] || printf 'reason=%s\n' "${reason//$nl/ }"
        [ -z "$command" ] || printf 'command=%s\n' "${command//$nl/ }"
        [ -z "$kind" ] || printf 'kind=%s\n' "$kind"
        [ -z "$output" ] || printf 'output=%s\n' "$output"
    } >"$staged" || ! chmod 644 "$staged" ||
        ! { [ -z "${HASHD_BROWSER_INSTALL_RESULT:-}" ] || cp "$staged" "$HASHD_BROWSER_INSTALL_RESULT"; } ||
        ! mv -f "$staged" "$file"; then
        rm -f "$staged"
        echo "Could not record the browser install outcome in $file" >&2
        return 1
    fi
}

# read_browser_install_status <key> [file] prints the value of key recorded in
# file (default: the shared record), nothing when the file or the key is absent.
read_browser_install_status() {
    local line file="${2-$TOOLS_DIR/$BROWSER_INSTALL_STATUS}"
    [ -f "$file" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            "$1="*) printf '%s\n' "${line#"$1="}"; return 0 ;;
        esac
    done <"$file"
}

# install_playwright's EXIT trap. Removes the staging files, then records the
# attempt's outcome. set +e: a cleanup failure must not replace the install's
# exit status.
finish_playwright_install() {
    local status="$1"
    set +e
    [ -z "$tmp" ] || rm -rf "$tmp"
    [ -z "$link" ] || rm -f "$link"
    if [ "$status" -eq 0 ]; then
        write_browser_install_status succeeded "" "$browser_setup_command"
    else
        # The installed runtime tried first failed to start for no named
        # reason, and its replacement failed too: its error is shown and
        # recorded now, kept from the moment it was hidden.
        if [ -n "$reused_failure" ] && [ -z "$browser_kind" ]; then
            echo "The installed browser runtime, tried first, did not start:" >&2
            printf '%s\n' "$reused_failure" >&2
            browser_output="${browser_output:+$browser_output$'\n'}$reused_failure"
        fi
        write_browser_install_status failed "$browser_failure" "$browser_setup_command" "$browser_kind" "$browser_output"
    fi
}

install_playwright() (
    # Subshell owns temporary files/traps; a failed upgrade leaves the old
    # executable and its browser untouched. Old runtimes may still own sessions.
    set -e
    local platform expected_sha libatomic_url="" libatomic_sha="" script_dir lock_dir runtime identity installed prefix reused=0
    # The EXIT trap reads tmp, link, browser_failure, browser_setup_command,
    # browser_kind and browser_output, so they are not local: when the caller
    # redirects this call (install_playwright 2>file), errexit from a builtin
    # or function unwinds locals before the trap runs. The subshell keeps them
    # from reaching the caller. browser_failure names the step running now, so whichever step
    # fails, the recorded reason is that step's.
    tmp= link= browser_setup_command= browser_kind= browser_output= reused_failure=
    browser_failure="could not create a browser staging directory in $TOOLS_DIR"
    trap 'finish_playwright_install $?' EXIT
    case "$OS/$RAW_ARCH" in
        linux/x86_64|linux/amd64)
            platform=linux-x64; expected_sha="$BROWSER_NODE_SHA_LINUX_X64"
            libatomic_url="$BROWSER_NODE_LIBATOMIC_URL_LINUX_X64"; libatomic_sha="$BROWSER_NODE_LIBATOMIC_SHA_LINUX_X64"
            ;;
        linux/aarch64|linux/arm64)
            platform=linux-arm64; expected_sha="$BROWSER_NODE_SHA_LINUX_ARM64"
            libatomic_url="$BROWSER_NODE_LIBATOMIC_URL_LINUX_ARM64"; libatomic_sha="$BROWSER_NODE_LIBATOMIC_SHA_LINUX_ARM64"
            ;;
        darwin/aarch64|darwin/arm64) platform=darwin-arm64; expected_sha="$BROWSER_NODE_SHA_DARWIN_ARM64" ;;
        *)
            browser_failure="unsupported browser platform: $OS/$RAW_ARCH"
            echo "Unsupported browser platform: $OS/$RAW_ARCH" >&2
            exit 1
            ;;
    esac
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    lock_dir="${1:-$script_dir/../vendor/playwright}"
    tmp="$(mktemp -d "$TOOLS_DIR/.playwright.XXXXXX")"
    link="$tmp/link"
    browser_failure="the browser lock files package.json and package-lock.json are missing from $lock_dir"
    cp "$lock_dir/package.json" "$lock_dir/package-lock.json" "$tmp/"
    browser_failure="could not compute the browser runtime identity (sha256sum or shasum is required)"
    # Include the wrapper/smoke revision and the Node and libatomic assets in
    # the installed identity.
    printf '%s\n' "wrapper-v2 $expected_sha $libatomic_sha" > "$tmp/identity"
    cat "$tmp/package.json" "$tmp/package-lock.json" >> "$tmp/identity"
    identity="$(sha256_file "$tmp/identity")"
    installed="$(readlink "$TOOLS_DIR/playwright-cli" || true)"
    runtime="$TOOLS_DIR/$(dirname "${installed:-missing}")"
    browser_failure="the browser smoke test failed: the headless browser did not start or could not drive a page"
    if [ -n "$installed" ] && [ -x "$runtime/playwright-cli" ] && [ -f "$runtime/identity" ] && \
        [ "$(sha256_file "$runtime/identity")" = "$identity" ]; then
        # browser_smoke and check_browser_libraries check each of their own
        # steps, so the `if` and `||` cost them no errexit.
        if browser_smoke "$runtime" quiet; then
            reused=1
        elif [ -z "$browser_kind" ]; then
            # Kept, not shown: a fresh download replaces this runtime, and
            # the error is reported only if that replacement fails too.
            reused_failure="$browser_output"
            if [ "$OS" = linux ]; then
                # A start failing for no named reason may be a library removed
                # since the install, which a fresh download would lack too.
                browser_failure="the browser's shared libraries could not be checked"
                check_browser_libraries "$runtime" || :
            fi
        fi
        # This release's runtime refused to start for a named reason: a fresh
        # download of the same runtime would meet the same refusal.
        [ -z "$browser_kind" ] || exit 1
    fi
    if [ "$reused" = 1 ]; then
        # The runtime starts, so its libraries are present; the check still
        # records a missing font for `hashd browser setup`, with or without
        # ldd: the start has already shown the libraries are there.
        if [ "$OS" = linux ]; then
            browser_failure="the browser's shared libraries could not be checked"
            check_browser_libraries "$runtime" started
        fi
        log "playwright" "locked runtime already installed"
    else
        browser_output=
        runtime="$tmp"
        browser_failure="the Node.js $BROWSER_NODE_VERSION download for the browser runtime failed"
        curl -fsSL --retry 3 --connect-timeout 10 --max-time 300 \
            "https://nodejs.org/dist/v$BROWSER_NODE_VERSION/node-v$BROWSER_NODE_VERSION-$platform.tar.gz" \
            -o "$tmp/node.tar.gz"
        if [ "$(sha256_file "$tmp/node.tar.gz")" != "$expected_sha" ]; then
            browser_failure="the Node.js $BROWSER_NODE_VERSION download did not match its pinned SHA256 checksum"
            echo "Node SHA256 mismatch; browser installation refused" >&2
            exit 1
        fi
        if [ -n "$libatomic_url" ]; then
            browser_failure="the libatomic download for the browser runtime failed"
            curl -fsSL --retry 3 --connect-timeout 10 --max-time 300 "$libatomic_url" -o "$tmp/libatomic.tar.gz"
            if [ "$(sha256_file "$tmp/libatomic.tar.gz")" != "$libatomic_sha" ]; then
                browser_failure="the libatomic download did not match its pinned SHA256 checksum"
                echo "libatomic SHA256 mismatch; browser installation refused" >&2
                exit 1
            fi
        fi
        browser_failure="the downloaded Node.js $BROWSER_NODE_VERSION could not be unpacked or run"
        mkdir "$tmp/node"
        tar -xzf "$tmp/node.tar.gz" --strip-components=1 -C "$tmp/node"
        rm "$tmp/node.tar.gz"
        if [ -n "$libatomic_url" ]; then
            mkdir "$tmp/node/lib-hashd"
            tar -xzf "$tmp/libatomic.tar.gz" --strip-components=1 -C "$tmp/node/lib-hashd" lib/libatomic.so.1.2.0
            mv "$tmp/node/lib-hashd/libatomic.so.1.2.0" "$tmp/node/lib-hashd/libatomic.so.1"
            rm "$tmp/libatomic.tar.gz"
        fi
        browser_output="$(browser_node "$tmp" --version 2>&1)" && [ "$browser_output" = "v$BROWSER_NODE_VERSION" ] ||
            { printf '%s\n' "$browser_output" >&2; exit 1; }
        browser_output=
        export PLAYWRIGHT_BROWSERS_PATH="$tmp/browsers"
        export PLAYWRIGHT_DOWNLOAD_CONNECTION_TIMEOUT=30000
        export npm_config_fetch_retries=2 npm_config_fetch_timeout=60000
        browser_failure="npm could not install the locked Playwright packages"
        # npm is given the staging dir with its symbolic links resolved: under
        # a linked path (macOS /tmp is /private/tmp) npm 11.20 takes the root
        # for a link and refuses the lock file ("Missing: .playwright.XXXXXX@
        # from lock file").
        prefix="$(cd "$tmp" && pwd -P)"
        browser_node "$tmp" "$tmp/node/lib/node_modules/npm/bin/npm-cli.js" ci \
            --prefix "$prefix" --ignore-scripts --no-audit --no-fund
        # Playwright's own post-download host check would print its own
        # install-deps and apt-get advice beside check_browser_libraries' one
        # command, apt advice on rpm hosts included. Download errors still
        # fail the step, and the smoke's launch runs Playwright's check. A
        # prefix assignment, not env(1): env reads any argument containing
        # "=" as an assignment, and $tmp lives under the operator's tools dir.
        browser_failure="the Chromium headless shell download failed"
        PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1 \
            browser_node "$tmp" "$tmp/node_modules/playwright/cli.js" install chromium --only-shell
        # A missing library otherwise shows up only as a browser that will not start.
        if [ "$OS" = linux ]; then
            browser_failure="the browser's shared libraries could not be checked"
            check_browser_libraries "$tmp"
        fi
        browser_failure="the browser smoke test failed: the headless browser did not start or could not drive a page"
        browser_smoke "$tmp"
        browser_failure="the browser runtime could not be published to $TOOLS_DIR/playwright-cli"
        cat > "$tmp/playwright-cli" <<'BROWSER_WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
script="$0"
if [ -L "$script" ]; then script="$(dirname "$script")/$(readlink "$script")"; fi
root="$(cd "$(dirname "$script")" && pwd)"
export PLAYWRIGHT_BROWSERS_PATH="$root/browsers"
export NO_UPDATE_NOTIFIER=1
# The runtime's own libatomic (Linux only); see browser_node in install-tools.sh.
if [ -d "$root/node/lib-hashd" ]; then
    export LD_LIBRARY_PATH="$root/node/lib-hashd${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
exec "$root/node/bin/node" "$root/node_modules/@playwright/cli/playwright-cli.js" "$@"
BROWSER_WRAPPER
        chmod 755 "$tmp/playwright-cli"
        "$tmp/playwright-cli" --version
        # Each successful install has its own directory. Switching a symlink
        # is atomic even with concurrent installers; existing sessions retain
        # their resolved executable and old runtime until they finish.
        link="$(mktemp "${HASHD_BROWSER_PREPARE_DIR:-$TOOLS_DIR}/.playwright-link.XXXXXX")"
        rm "$link"
        if [ -n "${HASHD_BROWSER_PREPARE_DIR:-}" ]; then
            # Keep the executable under the live tools dir's AppArmor scope,
            # but leave its launcher and outcome untouched until admission.
            printf '%s\n' "$runtime" > "$HASHD_BROWSER_PREPARE_DIR/.browser-prepared-runtime"
            # The launcher is published into TOOLS_DIR after admission;
            # both its wrapper and reuse check resolve this relative target there.
            ln -s "$(basename "$runtime")/playwright-cli" "$link"
            mv -f "$link" "$HASHD_BROWSER_PREPARE_DIR/playwright-cli"
        else
            ln -s "$(basename "$runtime")/playwright-cli" "$link"
            mv -f "$link" "$TOOLS_DIR/playwright-cli"
        fi
        # Published: the staging dir is now the runtime, not a leftover.
        tmp=
        log "playwright" "installed and browser verified -> $TOOLS_DIR/playwright-cli"
    fi
)

# browser_setup_hint_line prints, indented, the browser_setup_hint command
# labelled with the record it acts on: the tools dir's, which a concurrent
# installer may have replaced. A caller that names its own record
# (browser_caller_record) shows its own command, so nothing is printed then.
browser_setup_hint_line() {
    [ -z "${browser_caller_record:-}" ] || return 0
    echo "      To fix it, run: $(browser_setup_hint)"
    echo "      (it acts on the latest browser install record in $TOOLS_DIR: this attempt's unless another installer has finished since)"
}

# install_browser_runtime runs install_playwright and reports its failure. A
# failure only warns: the outcome is in the record, which callers read. A
# caller that names its own record (HASHD_BROWSER_INSTALL_RESULT:
# dist/install.sh) stops on a browser that cannot start (any kind) and
# reports it, with the setup command for its own record, so this neither
# warns that the install goes on nor names a command then.
install_browser_runtime() {
    # Do not call the subshell as an `if` condition: bash would disable errexit
    # throughout it, allowing a failed checksum/download to reach publication.
    # The WARN reports this attempt, so it reads an invocation-owned copy of
    # the record: a concurrent installer may replace the shared one.
    set +e
    browser_result="${HASHD_BROWSER_INSTALL_RESULT:-}" own_result= browser_caller_record="${HASHD_BROWSER_INSTALL_RESULT:-}"
    [ -n "$browser_result" ] || { own_result="$(mktemp)"; browser_result="$own_result"; }
    HASHD_BROWSER_INSTALL_RESULT="$browser_result" install_playwright
    browser_status=$?
    set -e
    browser_kind="$(read_browser_install_status kind "$browser_result")"
    if [ "$browser_status" -ne 0 ] && { [ -n "$own_result" ] || [ -z "$browser_kind" ]; }; then
        browser_failure="$(read_browser_install_status reason "$browser_result")"
        echo "WARN: browser installation failed (${browser_failure:-see error above}); existing runtime retained."
        echo "      Browser validation will be skipped if unavailable. Re-run the installer after fixing the reported dependency."
        case "$browser_kind" in
            libraries|sandbox) browser_setup_hint_line ;;
            root) echo "      Run hashd as an ordinary user; hashd never turns the browser's sandbox off." ;;
        esac
    fi
    [ -z "$own_result" ] || rm -f "$own_result"
}

# ---------------------------------------------------------------------
# --- Entry point ---
#
# Everything above this marker is definitions only, so the install tests can
# source it without running an install. Keep the marker line intact.
#
# `install-tools.sh cbm [flags]` installs only cbm with
# explicit platform/dest control (setup.sh and dist/build_wheel.sh use
# this); `install-tools.sh temporal` vendors only the temporal sidecar
# (the CI candidate-smoke gate uses this to leave its tool env otherwise
# unchanged); `install-tools.sh browser` installs only the browser runtime
# (dist/install.sh runs it against the staged release before it replaces the
# installed hashd); a bare run installs everything, including pinned cbm in
# the shared tools directory (or verifies the wheel's embedded copy);
# `install-tools.sh --without-browser` installs the
# same set minus the browser runtime, leaving a published runtime and the
# browser install record untouched (dist/install.sh always passes it, having
# run the browser leg first or skipped it for its --without-browser flag).
# Add future install_* calls here.
# ---------------------------------------------------------------------

if [[ "${1:-}" == "cbm" ]]; then
    shift
    install_cbm "$@"
    exit 0
fi
if [[ "${1:-}" == "temporal" ]]; then
    install_temporal
    exit 0
fi
if [[ "${1:-}" == "browser" ]]; then
    install_browser_runtime
    exit 0
fi
without_browser=0
if [[ "${1:-}" == "--without-browser" ]]; then
    without_browser=1
    shift
fi
if [[ -n "${1:-}" ]]; then
    echo "install-tools: unknown subcommand: $1 (expected 'cbm', 'temporal', 'browser', '--without-browser', or no argument)" >&2
    exit 2
fi

echo "Installing external tools into $TOOLS_DIR"
install_gitleaks
install_delta
install_ripgrep
install_temporal
install_forge_clis
install_cbm --dest "${HASHD_PACKAGE_BIN_DIR:-$TOOLS_DIR}/codebase-memory-mcp"
# Every install gets the managed browser runtime unless the operator asked for
# none. The skip is not an attempt, so it records no outcome; dist/install.sh
# reports it.
if [ "$without_browser" -eq 0 ]; then
    install_browser_runtime
fi
echo "Tool install complete."
