#!/bin/bash
# hashd installer
# Usage: curl -fsSL https://raw.githubusercontent.com/coderica-labs/hashd-code/main/install.sh | bash
#        ... | bash -s -- [--replace-install] [--without-browser] [--without-service] [--without-start] [--yes] [--version <tag>]
# --without-start installs everything without starting the server, so no keys are created (for fresh installs, image builds, and remote clients; refused when upgrading an existing local server installation).
# Intended for packaged wheel installs/upgrades.
# This script should be safe to re-run; install, migration, and restart work
# are expected to be idempotent.
# Shared, read-only preflight for source and packaged installers.

# Resolve existing symlinks and missing trailing components without GNU readlink -f.
hashd_install_path() (
    local path="$1" parent leaf target depth="${2:-0}"
    case "$path" in *$'\n'*) echo 'Error: installation paths must not contain newlines.' >&2; return 1 ;; esac
    [ "$depth" -lt 40 ] || return 1
    case "$path" in /*) ;; *) path="$PWD/$path" ;; esac
    [ "$path" != / ] || { printf '/\n'; return; }
    path="${path%/}"
    parent="$(dirname "$path")"
    leaf="$(basename "$path")"
    parent="$(hashd_install_path "$parent" "$((depth + 1))")" || return 1
    case "$leaf" in
        .) printf '%s\n' "$parent"; return ;;
        ..) dirname "$parent"; return ;;
    esac
    path="${parent%/}/$leaf"
    if [ -L "$path" ]; then
        target="$(readlink "$path")" || return 1
        case "$target" in /*) ;; *) target="$parent/$target" ;; esac
        hashd_install_path "$target" "$((depth + 1))"
    else
        printf '%s\n' "$path"
    fi
)

# Old installs have no receipt. Recognize the same source/package layouts as
# the CLI bootstrap; an arbitrary executable or dangling link is not proof.
hashd_install_legacy_root() {
    local launcher="$1" target="$1" root data dir link depth=0
    # Source inference checks each launch location before following its symlink,
    # including a cleaned checkout whose bin/hashd has not been rebuilt yet.
    while [ "$depth" -lt 20 ]; do
        dir="$(hashd_install_path "$(dirname "$target")")" || return 1
        for root in "$(dirname "$dir")" "$dir"; do
            if [ -f "$root/server/go.mod" ] &&
                grep -Eq '^[[:space:]]*module github\.com/codr1/hashd/server[[:space:]]*$' "$root/server/go.mod"; then
                printf '%s\n' "$root"
                return
            fi
        done
        [ -L "$target" ] || break
        link="$(readlink "$target")" || return 1
        case "$link" in /*) target="$link" ;; *) target="$dir/$link" ;; esac
        depth=$((depth + 1))
    done
    target="$(hashd_install_path "$launcher")" || return 1
    [ -f "$target" ] || return 1
    root="$(dirname "$(dirname "$target")")"
    for data in "$root"/lib/python*/site-packages/hashd_data \
        "$root"/lib64/python*/site-packages/hashd_data "$root"/Lib/site-packages/hashd_data; do
        if [ -d "$data/prompts" ] && [ -d "$data/templates" ] && [ -d "$data/schemas" ]; then
            hashd_install_path "$HOME/.hashd"
            return
        fi
    done
    return 1
}

hashd_install_receipt_root() {
    local launcher="$1" receipt version target root extra resolved
    receipt="$(dirname "$launcher")/.hashd-install"
    [ -e "$receipt" ] || [ -L "$receipt" ] || return 1
    [ -f "$receipt" ] && [ ! -L "$receipt" ] || return 2
    {
        IFS= read -r version && IFS= read -r target && IFS= read -r root &&
            ! IFS= read -r extra && [ -z "$extra" ]
    } < "$receipt" || return 2
    [ "$version" = hashd-install-v1 ] || return 2
    case "$root" in /*) ;; *) return 2 ;; esac
    resolved="$(hashd_install_path "$launcher")" || return 2
    [ "$target" = "$resolved" ] || return 1
    hashd_install_path "$root" || return 2
}

# With no override, retain a recorded custom root on an ordinary update. A
# different source checkout still proposes its own root and requires consent.
hashd_install_default_root() {
    local preferred="$1" default="$2" launcher legacy recorded
    while IFS= read -r launcher; do
        legacy="$(hashd_install_legacy_root "$launcher")" || legacy=""
        if [ "$legacy" = "$default" ] && recorded="$(hashd_install_receipt_root "$launcher")"; then
            printf '%s\n' "$recorded"
            return
        fi
    done < <(hashd_install_launchers "$preferred")
    printf '%s\n' "$default"
}

hashd_install_check() {
    local launcher="$1" proposed="$2" replacement="$3" proposed_binary="$4"
    local target current rc
    [ -e "$launcher" ] || [ -L "$launcher" ] || return 0
    target="$(hashd_install_path "$launcher")" || target="unresolved: $launcher"
    if current="$(hashd_install_receipt_root "$launcher")"; then
        :
    else
        rc=$?
        # The CLI bootstrap puts the package's own bin directory on PATH: its
        # hashd has no receipt beside it, but when the receipted launcher
        # resolves to that same executable it is that installation.
        local own="${UV_TOOL_BIN_DIR:-$HOME/.local/bin}/hashd"
        if [ "$rc" = 1 ] && [ "$(hashd_install_path "$own" 2>/dev/null)" = "$target" ] &&
            current="$(hashd_install_receipt_root "$own")"; then
            :
        elif [ "$rc" = 1 ]; then
            current="$(hashd_install_legacy_root "$launcher")" || current=""
        fi
        [ -n "$current" ] || current="unknown (installation could not be identified)"
    fi
    [ "$current" != "$proposed" ] || return 0
    {
        if [ "$replacement" = 1 ]; then
            printf 'Replacing a competing hashd installation (--replace-install).\n'
        else
            printf 'Error: another hashd installation is already configured.\n'
        fi
        printf '\n  Existing command: %s\n  Existing executable: %s\n  Existing operations root: %s\n' "$launcher" "$target" "$current"
        printf '\n  Proposed executable: %s\n  Proposed operations root: %s\n\n' "$proposed_binary" "$proposed"
        printf '%s\n' \
            'Continuing would replace the installation used by the hashd command' \
            'and restart services against the proposed installation.' \
            'Existing data is not deleted or moved. Its projects, settings and' \
            'authentication do not carry over automatically. A fresh installation' \
            'uses solo mode; do not assume the existing team-mode authentication remains.'
        if [ "$replacement" != 1 ] && [ -n "${HASHD_OPS_ROOT:-}" ] &&
            [ "$(hashd_install_path "$HASHD_OPS_ROOT")" = "$proposed" ]; then
            printf '\n%s\n' \
                'No installation changes have been made.' \
                "The proposed operations root comes from the exported HASHD_OPS_ROOT ($HASHD_OPS_ROOT)." \
                'To update the existing installation and keep its operations root, unset HASHD_OPS_ROOT,' \
                'remove it from your shell profile, and run the same command again.' \
                "To make $proposed this installation's operations root, rerun this installer with --replace-install${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN --replace-install)}."
        elif [ "$replacement" != 1 ]; then
            printf '\n%s\n' \
                'No installation changes have been made.' \
                'To update normally, use the existing installation and operations root.' \
                "To explicitly replace it, rerun this installer with --replace-install${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN --replace-install)}."
        fi
    } >&2
    [ "$replacement" = 1 ]
}

# Check every launcher the installers may replace, plus the active PATH entry.
# Nothing here executes the old binary, touches its data, or contacts services.
hashd_install_launchers() {
    local launcher seen=$'\n'
    for launcher in "${1:-}" "$HOME/.local/bin/hashd" "${PIPX_BIN_DIR:-$HOME/.local/bin}/hashd" \
        "${UV_TOOL_BIN_DIR:-$HOME/.local/bin}/hashd" "$(type -P hashd || true)"; do
        [ -n "$launcher" ] || continue
        case "$seen" in *$'\n'"$launcher"$'\n'*) continue ;; esac
        seen+="$launcher"$'\n'
        printf '%s\n' "$launcher"
    done
}

hashd_install_preflight() {
    local proposed="$1" replacement="$2" proposed_binary="$3" launcher
    proposed="$(hashd_install_path "$proposed")" || {
        echo 'Error: cannot resolve the proposed operations root; no installation changes made.' >&2
        return 1
    }
    while IFS= read -r launcher; do
        hashd_install_check "$launcher" "$proposed" "$replacement" "$proposed_binary" || return 1
    done < <(hashd_install_launchers)
}

# Bind the selected root to the installed executable, not to a release version.
# A receipt from a replaced launcher cannot authorize an unrelated installation.
hashd_install_record() (
    local launcher="$1" root="$2" target receipt staged
    target="$(hashd_install_path "$launcher")" || return 1
    root="$(hashd_install_path "$root")" || return 1
    case "$target$root" in *$'\n'*) echo 'Error: installation paths must not contain newlines.' >&2; return 1 ;; esac
    receipt="$(dirname "$launcher")/.hashd-install"
    [ ! -d "$receipt" ] || { echo "Error: $receipt is a directory, not an installation receipt." >&2; return 1; }
    staged="$(mktemp "${receipt}.XXXXXX")" || return 1
    trap 'rm -f "$staged"' EXIT
    printf 'hashd-install-v1\n%s\n%s\n' "$target" "$root" > "$staged" || return 1
    mv -f "$staged" "$receipt"
)

# Preserve before rebuilding a checkout or asking a wheel manager to replace it.
# Prints only a completed payload's location; no output means a fresh/client
# install. Callers must check the status before publishing an upgrade handoff.
# The retained layout is a Go carrier, understood by even older bootstrap code.
hashd_install_preserve() (
    local preferred="${1:-}" launcher target root legacy data="" bin item cause recovered receipt installed_launcher
    local staged="" published=0 tools="${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}"
    local store="$HOME/.local/state/hashd/retained" digest python="${HASHD_PYTHON:-}" python_bin
    umask 077
    trap '[ "$published" = 1 ] || { [ -z "$staged" ] || rm -rf "$staged"; }' EXIT
    launcher=""
    while IFS= read -r item; do
        if [ -e "$item" ] || [ -L "$item" ]; then
            launcher="$item"
            break
        fi
    done < <(hashd_install_launchers "$preferred")
    [ -n "$launcher" ] || return 0

    if root="$(hashd_install_receipt_root "$launcher")"; then
        :
    else
        local rc=$?
        if [ "$rc" = 1 ]; then
            root="$(hashd_install_legacy_root "$launcher")" || root=""
        fi
        [ -n "$root" ] || hashd_install_preserve_error "$launcher" \
            'The prior installation ownership or operations root could not be identified.'
    fi
    installed_launcher="$launcher"
    # Recovery runs a retained carrier while the installed launcher still points
    # at the failed candidate. Keep that selection across later installer attempts.
    receipt="$(dirname "$launcher")/hashd-install-recovery"
    if [ -f "$receipt" ]; then
        recovered="$(cat "$receipt")" || hashd_install_preserve_error "$receipt" 'Cannot read the recovered build selection.'
        [ "$(hashd_install_receipt_root "$recovered/bin/hashd")" = "$root" ] ||
            hashd_install_preserve_error "$receipt" 'The recovered build does not belong to this installation.'
        launcher="$recovered/bin/hashd"
        tools="$recovered/tools"
        python="$recovered/bin/python"
    fi
    target="$(hashd_install_path "$launcher")" || hashd_install_preserve_error "$launcher" 'Cannot resolve the prior executable.'
    legacy="$(hashd_install_legacy_root "$launcher")" || legacy=""
    if [ -n "$legacy" ] && [ -f "$legacy/server/go.mod" ]; then
        data="$legacy"
        bin="$legacy/bin"
        python="${python:-$legacy/.venv/bin/python}"
    else
        bin="$(dirname "$target")"
        python_bin="$bin"
        for item in "$python_bin/python" "$python_bin/python3" "$python_bin/python.exe" "$python_bin"/python3.[0-9]*; do
            if [ -f "$item" ] && [ -x "$item" ]; then
                python="$item"
                break
            fi
        done
        for item in "$(dirname "$bin")"/lib/python*/site-packages/hashd_data \
            "$(dirname "$bin")"/lib64/python*/site-packages/hashd_data \
            "$(dirname "$bin")"/Lib/site-packages/hashd_data; do
            if [ -d "$item/prompts" ] && [ -d "$item/templates" ] && [ -d "$item/schemas" ]; then
                data="$item"
                break
            fi
        done
        # Some earlier carriers keep their executables beside the resources.
        [ ! -f "$data/bin/hashd" ] || bin="$data/bin"
    fi
    [ -n "$python" ] || hashd_install_preserve_error "$target (adjacent Python)" 'The prior helper interpreter is missing.'
    # Match restart's effective client connection, including saved settings,
    # and its host-local decision. The old CLI is never executed. Use its Python
    # environment for YAML, before requiring any server-only payloads.
    cause="$("$python" - <<'CONNECTION' 2>&1
import ipaddress
import os
from pathlib import Path
import socket
import sys
from urllib.parse import urlsplit

endpoint = os.environ.get('HASHD_SERVER_URL', '').strip()
if not endpoint:
    config_home = (Path.home() / 'Library/Application Support' if sys.platform == 'darwin'
                   else Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config'))
    config = config_home / 'hashd/config.yaml'
    if config.is_file():
        import yaml
        endpoint = (yaml.safe_load(config.read_text()) or {}).get('server_url', '').strip()

# An invalid endpoint is reported by restart's normal start path; it must not
# silently opt out of preservation.
try:
    host = urlsplit(endpoint).hostname
except ValueError:
    host = None

def local_address(family, address):
    ip = ipaddress.ip_address(address[0].split('%')[0])
    if ip.is_loopback or ip.is_unspecified:
        return True
    # Binding an ephemeral port asks the kernel whether this host owns the
    # address, without contacting the server or depending on its availability.
    candidates = [address]
    # An IPv6 link-local address binds only through its interface, and a
    # resolver may name it without one: nss-myhostname does, for the host's
    # own name. Restart counts such an address local when any interface holds
    # it, so each interface is asked.
    if family == socket.AF_INET6 and ip.is_link_local and not address[3]:
        candidates = [address[:3] + (index,) for index, _ in socket.if_nameindex()]
    for candidate in candidates:
        try:
            with socket.socket(family, socket.SOCK_STREAM) as probe:
                probe.bind(candidate)
            return True
        except OSError:
            continue
    return False

if not host:
    local = True
else:
    try:
        addresses = socket.getaddrinfo(host, 0, type=socket.SOCK_STREAM)
        local = bool(addresses) and all(local_address(family, address)
                                       for family, _, _, _, address in addresses)
    except socket.gaierror:
        local = False
print('local' if local else 'remote')
CONNECTION
)" || hashd_install_preserve_error "$python (client connection)" "$cause"
    [ "$cause" != remote ] || return 0
    [ "$cause" = local ] || hashd_install_preserve_error "$python (client connection)" 'The prior interpreter did not classify the server endpoint.'
    [ -n "$data" ] || hashd_install_preserve_error "$target" 'The prior runtime data directory is missing.'
    for item in "$python" "$target" "$bin/hashd-server" "$tools/temporal-server" "$tools/temporal-sql-tool"; do
        [ -f "$item" ] && [ -x "$item" ] || hashd_install_preserve_error "$item" 'Required executable is missing or is not executable.'
    done
    for item in prompts templates schemas agent_policies docs; do
        [ -d "$data/$item" ] || hashd_install_preserve_error "$data/$item" 'Required runtime resource directory is missing.'
    done
    digest="$(hashd_install_sha256_tool)" || hashd_install_preserve_error 'SHA-256 tool' "$digest"
    cause="$(mkdir -p "$store" 2>&1)" || hashd_install_preserve_error "$store" "$cause"
    staged="$(mktemp -d "$store/build.XXXXXX" 2>&1)" || hashd_install_preserve_error "$store" "$staged"
    local retained_data="$staged/lib/python3.11/site-packages/hashd_data"
    cause="$(mkdir -p "$staged/bin" "$retained_data" "$staged/tools" 2>&1)" || hashd_install_preserve_error "$staged" "$cause"
    # Dereference links: wheel managers and source builds may remove or overwrite
    # their targets. Never retain hard links to mutable installation bytes.
    hashd_install_preserve_copy "$target" "$staged/bin/hashd"
    for item in hashd-server hashd-fence hashd-web codebase-memory-mcp; do
        if [ -e "$bin/$item" ]; then
            hashd_install_preserve_copy "$bin/$item" "$staged/bin/$item"
        fi
    done
    for item in prompts templates schemas agent_policies docs; do
        hashd_install_preserve_copy "$data/$item" "$retained_data/$item"
    done
    hashd_install_preserve_copy "$tools/." "$staged/tools/"
    # The Playwright wrapper resolves assets relative to its own location.
    # Recreate its launcher link into the independently copied runtime instead
    # of leaving the dereferenced wrapper detached at the tools root.
    if [ -L "$tools/playwright-cli" ]; then
        local browser tools_root browser_link
        browser="$(hashd_install_path "$tools/playwright-cli")" || hashd_install_preserve_error "$tools/playwright-cli" 'Cannot resolve the browser runtime.'
        tools_root="$(hashd_install_path "$tools")" || hashd_install_preserve_error "$tools" 'Cannot resolve the tools directory.'
        case "$browser" in
            "$tools_root"/*) browser_link="${browser#"$tools_root"/}" ;;
            *)
                cause="$(mkdir -p "$staged/browser" 2>&1)" || hashd_install_preserve_error "$staged/browser" "$cause"
                hashd_install_preserve_copy "$(dirname "$browser")/." "$staged/browser/"
                browser_link="../browser/$(basename "$browser")"
                ;;
        esac
        cause="$(rm -f "$staged/tools/playwright-cli" && ln -s "$browser_link" "$staged/tools/playwright-cli" 2>&1)" || hashd_install_preserve_error "$tools/playwright-cli" "$cause"
    fi
    hashd_install_preserve_python "$python" "$staged"
    cause="$(hashd_install_record "$staged/bin/hashd" "$root" 2>&1)" || hashd_install_preserve_error 'retained installation receipt' "$cause"
    # Fingerprint the retained executables, without executing the old CLI.
    cause="$(cd "$staged/bin" && $digest hashd hashd-server 2>&1)" || hashd_install_preserve_error 'build identity' "$cause"
    printf '%s\n' "$cause" > "$staged/build-identity" || hashd_install_preserve_error "$staged/build-identity" 'Cannot write the build identity.'
    # Bash-quoted metadata can be sourced by the entry-point handoff. Keep the
    # operations root separate from the relocated immutable runtime resources.
    {
        printf 'HASHD_PREVIOUS_LAUNCHER=%q\n' "$installed_launcher"
        printf 'HASHD_PREVIOUS_EXECUTABLE=%q\n' "$target"
        printf 'HASHD_PREVIOUS_OPS_ROOT=%q\n' "$root"
        printf 'HASHD_PREVIOUS_BUILD_ID=%q\n' "$staged/build-identity"
        printf 'HASHD_PREVIOUS_LOCATION=%q\n' "$staged"
        printf 'export HASHD_OPS_ROOT=%q\n' "$root"
        printf 'export HASHD_ROOT=%q\n' "$retained_data"
        printf 'export HASHD_PACKAGE_BIN_DIR=%q\n' "$staged/bin"
        printf 'export HASHD_TOOLS_DIR=%q\n' "$staged/tools"
        printf 'export HASHD_PYTHON=%q\n' "$staged/bin/python"
        printf 'export PATH=%q:"$PATH"\n' "$staged/bin"
    } > "$staged/handoff.sh" || hashd_install_preserve_error "$staged/handoff.sh" 'Cannot write the retained build handoff.'
    published=1
    printf '%s\n' "$staged"
)

# hashd_install_sha256_tool: print the command that computes a SHA-256 here, or
# why there is none.
hashd_install_sha256_tool() {
    if command -v sha256sum >/dev/null 2>&1; then
        echo sha256sum
    elif command -v shasum >/dev/null 2>&1; then
        echo 'shasum -a 256'
    else
        echo 'Neither sha256sum nor shasum is available; install one with the system package manager.'
        return 1
    fi
}

hashd_install_preserve_copy() {
    local cause
    cause="$(cp -RLp "$1" "$2" 2>&1)" || hashd_install_preserve_error "$1" "$cause"
}

# Copy Python's runtime and helper packages without keeping virtualenv symlinks
# or editable .pth paths into a checkout that setup.sh is about to replace.
hashd_install_preserve_python() {
    local cause
    cause="$("$1" - "$2" <<'PYTHON' 2>&1
from pathlib import Path
import shutil
import sys
import sysconfig

root = Path(sys.argv[1])
runtime = root / 'python-base'
stdlib = runtime / sys.platlibdir / ('python' + sysconfig.get_python_version())
environment = root / 'python-env'
packages = environment / 'lib' / ('python' + sysconfig.get_python_version()) / 'site-packages'
(runtime / 'bin').mkdir(parents=True)
shutil.copy2(Path(sys.executable).resolve(), runtime / 'bin/python')
# The stdlib is outside a virtualenv. Exclude its unrelated global packages;
# the helper environment's own purelib/platlib are copied below.
shutil.copytree(sysconfig.get_path('stdlib'), stdlib,
                ignore=shutil.ignore_patterns('site-packages', 'dist-packages'))
libdir = Path(sysconfig.get_config_var('LIBDIR'))
# Keep the shared Python library beside the relocated runtime as well. The
# managed interpreters uv uses resolve this via their executable's rpath.
for name in ('LDLIBRARY', 'INSTSONAME'):
    library = sysconfig.get_config_var(name)
    if library and (libdir / library).is_file():
        (runtime / 'lib').mkdir(exist_ok=True)
        shutil.copy2(libdir / library, runtime / 'lib' / Path(library).name)
packages.mkdir(parents=True)
(environment / 'bin').mkdir()
(environment / 'bin/python').symlink_to('../../python-base/bin/python')
(environment / 'pyvenv.cfg').write_text(
    'home = ' + str(runtime / 'bin') + '\ninclude-system-site-packages = false\n')
paths = {}
for key in ('purelib', 'platlib'):
    original = Path(sysconfig.get_path(key)).resolve()
    if original in paths:
        continue
    paths[original] = packages
    shutil.copytree(original, packages, dirs_exist_ok=True)

# uv/setuptools workspace installs use path-only .pth entries for their src
# directories. Snapshot these bytes too; copying just site-packages would keep
# importing the newly replaced checkout. Leave executable .pth hooks intact.
for original in list(paths):
    for pth in original.glob('*.pth'):
        lines = []
        for line in pth.read_text().splitlines():
            if not line.strip() or line.startswith(('#', 'import ', 'import\t')):
                lines.append(line)
                continue
            source = (original / line).resolve()
            if source not in paths:
                destination = environment / 'editable' / str(len(paths))
                shutil.copytree(source, destination)
                paths[source] = destination
            lines.append(str(paths[source]))
        (packages / pth.name).write_text('\n'.join(lines) + '\n')

# An adjacent launcher lets packaged bootstrap resolve the retained interpreter
# by its existing rules. PYTHONHOME is private to this helper process, so it
# cannot redirect a different Python launched by an agent.
(root / 'bin/python').write_text('''#!/bin/bash
root="$(cd "$(dirname "$0")/.." && pwd)"
export PYTHONHOME="$root/python-base"
export LD_LIBRARY_PATH="$root/python-base/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export DYLD_LIBRARY_PATH="$root/python-base/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
exec "$root/python-env/bin/python" "$@"
''')
(root / 'bin/python').chmod(0o755)
PYTHON
)" || hashd_install_preserve_error "$1 (Python runtime and helper packages)" "$cause"
    cause="$("$2/bin/python" -c 'import hashd_client.connector_host' 2>&1)" || \
        hashd_install_preserve_error "$2/bin/python (retained helper environment)" "$cause"
}

hashd_install_preserve_error() {
    die 'Could not preserve the previous runnable hashd build' \
        'install.preserve_previous' \
        "Prerequisite: $1\nCause: $2" \
        "Restore the named prerequisite from the existing installation, or correct the reported filesystem error, then rerun this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}." \
        'Keep the existing installation in place until preservation succeeds; no retained build handoff was published.'
}

hashd_install_preserved_outcome() {
    local status=${1:-$?}
    [ -n "$PREVIOUS_LOCATION" ] || return "$status"
    if [ "$status" -eq 0 ]; then
        # Restart returns restart.release_unconfirmed while startup or workflow
        # release is unresolved, so success also authorizes payload cleanup.
        # The operations root may have moved during this successful upgrade.
        # Clear only selection records for the carrier this attempt preserved.
        (
            local failures=() cause selection recovered launcher receipt
            source "$PREVIOUS_LOCATION/handoff.sh" || die \
                'Could not read the retained build handoff' 'install.recovery_cleanup' \
                "Path: $PREVIOUS_LOCATION/handoff.sh" \
                'Restore read access to the handoff before retrying selection cleanup.'
            recovered="$(dirname "$(dirname "$HASHD_PREVIOUS_EXECUTABLE")")"
            recovered="$(hashd_install_path "$recovered")" || die \
                'Could not resolve the recovered build path' 'install.recovery_cleanup' \
                "Path: $HASHD_PREVIOUS_EXECUTABLE" \
                'Correct the retained build path before retrying selection cleanup.'
            while IFS= read -r launcher; do
                receipt="$(dirname "$launcher")/hashd-install-recovery"
                [ -f "$receipt" ] || continue
                if selection="$(cat "$receipt" 2>&1)"; then
                    if ! selection="$(hashd_install_path "$selection" 2>&1)"; then
                        failures+=("Could not resolve selection in $receipt: $selection")
                        continue
                    fi
                    if [ "$selection" = "$recovered" ]; then
                        if cause="$(rm -f "$receipt" 2>&1)"; then
                            :
                        else
                            failures+=("Could not remove $receipt: $cause")
                        fi
                    fi
                else
                    failures+=("Could not read $receipt: $selection")
                fi
            done < <(hashd_install_launchers "$HASHD_PREVIOUS_LAUNCHER")
            if [ "${#failures[@]}" -gt 0 ]; then
                printf -v cause '%s\n' "${failures[@]}"
                die 'Could not clear recovered build selections' 'install.recovery_cleanup' \
                    "$cause" \
                    'Correct the reported filesystem errors and retry selection cleanup before installing again.' \
                    "Previous runnable build retained at: $PREVIOUS_LOCATION"
            fi
        ) || return 1
        rm -rf "$PREVIOUS_LOCATION"
    else
        printf '\nPrevious runnable build retained at: %s\n' "$PREVIOUS_LOCATION" >&2
        printf 'Recovery environment: %s/handoff.sh\n' "$PREVIOUS_LOCATION" >&2
    fi
    return "$status"
}

# Keep wheel cleanup independent of retained payloads and the attempt's status.
hashd_install_packaged_outcome() {
    local status=$?
    cleanup_release_preparation
    hashd_install_preserved_outcome "$status" || status=$?
    upgrade_step_outcome "$status"
}

REPO="coderica-labs/hashd-code"
COMPLETION_MARKER="# hashd/wf completions (managed by hashd install scripts -- drop after v1.0 once everyone has migrated)"

# --- Output: restrained color + step markers ---
#
# Quiet by default: one line per real step. Color is used sparingly and only
# when stdout is a TTY and NO_COLOR is unset (https://no-color.org). Errors
# render in the same error:/-->/Suggestions: shape as server/internal/diagnostic
# so the installer and `hashd doctor` speak with one voice.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_GREEN=$'\033[32m'
    C_BLUE=$'\033[34m'
    C_DIM=$'\033[2m'
    C_BOLD=$'\033[1m'
    C_RED=$'\033[31m'
    C_RESET=$'\033[0m'
else
    C_GREEN=""
    C_BLUE=""
    C_DIM=""
    C_BOLD=""
    C_RED=""
    C_RESET=""
fi

# step: announce the start of a real step ("-> doing the thing").
step() {
    printf '%s->%s %s\n' "$C_BLUE" "$C_RESET" "$1"
}

# ok: confirm a step finished ("  + result"), optionally with dim detail.
ok() {
    if [ -n "${2:-}" ]; then
        printf '  %s+%s %s %s%s%s\n' "$C_GREEN" "$C_RESET" "$1" "$C_DIM" "$2" "$C_RESET"
    else
        printf '  %s+%s %s\n' "$C_GREEN" "$C_RESET" "$1"
    fi
}

# verified: surface the SHA-256 check the installer already performs.
verified() {
    printf '  %s+%s %s %sverified%s\n' "$C_GREEN" "$C_RESET" "$1" "$C_DIM" "$C_RESET"
}

# note: dim, secondary information.
note() {
    printf '  %s%s%s\n' "$C_DIM" "$1" "$C_RESET"
}

# die: render a structured diagnostic and exit non-zero.
#
# Usage: [DIE_STATUS=<status>] die "<title>" "<source>" "<explanation>" "<help line>" ["<help line>" ...]
# The explanation may contain literal "\n" for multi-line context. Help lines
# render as a "Suggestions:" bullet list -- give the ONE OS-correct fix command,
# not a multi-platform menu. The exit status is DIE_STATUS when set (the
# browser stop exits BROWSER_MISSING_EXIT), otherwise 1.
die() {
    local title="$1" source="$2" explanation="$3"
    shift 3
    printf '%serror:%s %s\n' "${C_RED}${C_BOLD}" "$C_RESET" "$title" >&2
    if [ -n "$source" ]; then
        printf '  --> %s\n' "$source" >&2
    fi
    if [ -n "$explanation" ]; then
        printf '\n' >&2
        printf '%b\n' "$explanation" | while IFS= read -r line; do
            printf '  %s\n' "$line" >&2
        done
    fi
    if [ "$#" -gt 0 ]; then
        printf '\nSuggestions:\n' >&2
        local hint
        for hint in "$@"; do
            printf '  - %s\n' "$hint" >&2
        done
    fi
    exit "${DIE_STATUS:-1}"
}

# --- uv bootstrap ---
#
# The Python -> pip -> pipx -> PEP-668 gauntlet hard-errors on a fresh modern
# box (Arch, Homebrew Python) where the system interpreter is
# externally-managed. uv sidesteps all of it: a single curl install with zero
# prereqs that can both provide a Python 3.11+ runtime and install the wheels
# via its pipx-equivalent (`uv tool install` + `--with` injected wheels).

UV_BIN=""

# uv_path: locate uv, preferring an already-on-PATH copy, then the standard
# installer location. Echoes the resolved path; returns non-zero if absent.
uv_path() {
    if command -v uv &>/dev/null; then
        command -v uv
        return 0
    fi
    if [ -x "$HOME/.local/bin/uv" ]; then
        echo "$HOME/.local/bin/uv"
        return 0
    fi
    return 1
}

# bootstrap_uv: ensure uv is installed, curl-bootstrapping it if missing.
# Sets UV_BIN to the resolved path. uv's installer needs no Python and no root.
bootstrap_uv() {
    if UV_BIN="$(uv_path)"; then
        ok "uv" "$("$UV_BIN" --version 2>/dev/null | extract_semver || echo present)"
        return 0
    fi
    step "Installing uv (provides Python 3.11+, no prerequisites)"
    if ! curl -fsSL https://astral.sh/uv/install.sh | sh >/dev/null 2>&1; then
        die "Could not install uv" \
            "install.uv_bootstrap" \
            "uv is hashd's zero-prerequisite path to a Python 3.11+ runtime, and the curl bootstrap from https://astral.sh failed.\nThis usually means no network access or a proxy blocking astral.sh." \
            "Install uv manually: https://docs.astral.sh/uv/getting-started/installation/" \
            "Then re-run: $INSTALL_RERUN"
    fi
    export PATH="$HOME/.local/bin:$PATH"
    if ! UV_BIN="$(uv_path)"; then
        die "uv installed but not found on PATH" \
            "install.uv_bootstrap" \
            "The uv installer ran but uv is not on PATH at \$HOME/.local/bin/uv." \
            "Open a new shell or run: export PATH=\"\$HOME/.local/bin:\$PATH\"" \
            "Then re-run: $INSTALL_RERUN"
    fi
    ok "uv installed" "$("$UV_BIN" --version 2>/dev/null | extract_semver || echo present)"
}

# move_pipx_hashd: finish moving a machine from pipx to uv, once uv has
# installed hashd. A uv failure stops the install before uv writes any entry
# point, so pipx's hashd is untouched. uv's hashd must run before pipx's copy
# goes; if it does not, pipx's entry points are linked back and the install
# stops. pipx removes only links into its own environment, so uv's hashd on
# PATH stays. Server data and settings are in neither tool's environment.
move_pipx_hashd() {
    local venvs bin_dir name
    if ! "$HASHD_BIN" --version </dev/null >/dev/null 2>&1; then
        # Every entry point uv replaced goes back to pipx's: hashd and
        # hashd-server, and the wf and ha aliases. pipx says where its
        # environments and links are (~/Library/Application Support/pipx on
        # macOS, ~/.local/share/pipx on Linux, or wherever it was told).
        venvs="$(pipx environment --value PIPX_LOCAL_VENVS 2>/dev/null)" || venvs=""
        bin_dir="$(pipx environment --value PIPX_BIN_DIR 2>/dev/null)" || bin_dir=""
        if [ -z "$venvs" ] || [ -z "$bin_dir" ] || [ ! -x "$venvs/hashd/bin/hashd" ]; then
            die "hashd installed by uv does not run" \
                "install.pipx_move" \
                "uv installed hashd, but \`$HASHD_BIN --version\` failed, and pipx did not name its hashd environment (\`pipx environment --value PIPX_LOCAL_VENVS\` answered \"$venvs\"), so the hashd installed by pipx could not be put back." \
                "Reinstall hashd under pipx, or re-run: $INSTALL_RERUN"
        fi
        for name in hashd hashd-server wf ha; do
            if [ -x "$venvs/hashd/bin/$name" ]; then
                ln -sf "$venvs/hashd/bin/$name" "$bin_dir/$name"
            elif [ "$name" = wf ] || [ "$name" = ha ]; then
                ln -sf hashd "$bin_dir/$name"
            fi
        done
        die "hashd installed by uv does not run" \
            "install.pipx_move" \
            "uv installed hashd, but \`$HASHD_BIN --version\` failed. The hashd installed by pipx is in place again." \
            "Re-run: $INSTALL_RERUN"
    fi
    pipx uninstall hashd >/dev/null 2>&1 || true
    PIPX_HASHD=0
    ok "Moved hashd from pipx to uv; the pipx copy is removed"
}

# install_via_uv: install hashd + all extra wheels through uv's pipx-equivalent.
# `uv tool install` makes the primary wheel's entry points (hashd, wf, ha,
# hashd-server)
# available on PATH; `--with` injects the bot/connector/tui wheels into the same
# managed environment. uv provides a Python 3.11+ interpreter itself, so this
# works even when the host has no system Python. When the release publishes a
# constraints file, --constraints pins its lock-resolved dependency versions in
# that environment; a release that predates the file is installed without one.
# The operator's own connector packages (load_connector_packages) go in with it:
# --force rebuilds the environment, so a package not named here is gone.
install_via_uv() {
    HASHD_BIN="${UV_TOOL_BIN_DIR:-$HOME/.local/bin}/hashd"
    step "Installing hashd via uv (Python 3.11 managed by uv)"
    uv_tool_install
    # The installed hashd is now this release's (upgrade_step_outcome).
    UPGRADE_REPLACING=replaced
    # uv tool installs land in ~/.local/bin by default; make sure it's wired up.
    "$UV_BIN" tool update-shell >/dev/null 2>&1 || true
    export PATH="$HOME/.local/bin:$PATH"
}

# uv_tool_install: the one `uv tool install` of the staged release, which
# install_via_uv runs for real and try_connector_packages in a scratch directory.
uv_tool_install() {
    local constraints=() connectors=() wheel
    for wheel in "${CONNECTORS[@]}"; do connectors+=(--with "$WORK_DIR/$wheel"); done
    for wheel in ${CONNECTOR_PACKAGES[@]+"${CONNECTOR_PACKAGES[@]}"}; do connectors+=(--with "$wheel"); done
    [ -z "$CONSTRAINTS" ] || constraints=(--constraints "$CONSTRAINTS")
    "$UV_BIN" tool install --force --python 3.11 \
        "${constraints[@]}" \
        --with "$CLIENT_WHEEL" \
        --with "$BOT_WHEEL" \
        "${connectors[@]}" \
        --with "$TUI_WHEEL" \
        "$WHEEL"
}

# The operator's own connector packages: wheels this installation has beside the
# release's, listed in $OPS_ROOT/config/connector-packages.sha256 in the format
# `sha256sum` writes ("<sha256>  <path>"). Blank lines and lines starting with #
# are skipped, and a relative path is relative to the list. No list, no
# packages. Shared by install.sh and setup.sh.
CONNECTOR_PACKAGES=()

# connector_packages_refused <title> <explanation>: stop before anything is
# replaced.
connector_packages_refused() {
    die "$1" "install.connector_packages" \
        "${2//\\/\\\\}\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
        "Correct $OPS_ROOT/config/connector-packages.sha256 or the package it names (docs/CONNECTORS.md, \"Install a private connector\")." \
        "Then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}."
}

# load_connector_packages: set CONNECTOR_PACKAGES to the listed wheels, or stop
# naming the one that is missing or changed. Each is copied into $WORK_DIR and
# the copy is what is checked and installed, so the file may change afterwards.
load_connector_packages() {
    local list="$OPS_ROOT/config/connector-packages.sha256" line path tool digest copy number=0
    local entry='^([[:xdigit:]]{64}) [ *](.+\.whl)$'
    CONNECTOR_PACKAGES=()
    [ -e "$list" ] || [ -L "$list" ] || return 0
    [ -f "$list" ] && [ -r "$list" ] || connector_packages_refused "Could not read the connector package list" "Path: $list"
    tool="$(hashd_install_sha256_tool)" || connector_packages_refused "Could not check your connector packages" "$tool"
    step "Checking your connector packages"
    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        case "$line" in ''|'#'*) continue ;; esac
        [[ "$line" =~ $entry ]] ||
            connector_packages_refused "Could not read the connector package list" \
                "Line $number of $list is not \"<sha256>  <path to a .whl file>\": $line"
        digest="$(tr A-F a-f <<<"${BASH_REMATCH[1]}")"
        path="${BASH_REMATCH[2]}"
        case "$path" in /*) ;; *) path="$OPS_ROOT/config/$path" ;; esac
        # uv reads the package's name and version from the file name, so the copy keeps it.
        copy="$WORK_DIR/connector-packages/$number/$(basename "$path")"
        mkdir -p "$(dirname "$copy")"
        [ -f "$path" ] && cp "$path" "$copy" ||
            connector_packages_refused "Connector package $(basename "$path") is missing" \
                "$list lists it, but $path could not be read."
        [ "$($tool <"$copy" | cut -d ' ' -f1)" = "$digest" ] ||
            connector_packages_refused "Connector package $(basename "$path") has changed" \
                "The SHA-256 of $path is not the one $list records."
        ok "$(basename "$path")"
        CONNECTOR_PACKAGES+=("$copy")
    done < "$list"
}

# try_connector_packages <release> <command...>: run the install <command> of
# <release> with the listed packages in $CONNECTOR_TRIAL, a scratch directory,
# and stop when they cannot be installed together. Does nothing without any.
try_connector_packages() {
    local release="$1" out names
    shift
    [ "${#CONNECTOR_PACKAGES[@]}" -gt 0 ] || return 0
    step "Checking that your connector packages install beside $release"
    names="$(printf '%s\n' "${CONNECTOR_PACKAGES[@]##*/}")"
    CONNECTOR_TRIAL="$WORK_DIR/connector-trial"
    out="$("$@" 2>&1)" || connector_packages_refused "Your connector packages could not be installed beside $release" \
        "Packages:"$'\n'"$names"$'\n'"Cause:"$'\n'"$out"
    rm -rf "$CONNECTOR_TRIAL"
}

# trial_uv_tool_install: uv_tool_install into $CONNECTOR_TRIAL.
trial_uv_tool_install() (
    export UV_TOOL_DIR="$CONNECTOR_TRIAL/tools" UV_TOOL_BIN_DIR="$CONNECTOR_TRIAL/bin"
    uv_tool_install
)

# git_install_hint: the OS-correct commands, one per line, that install git
# 2.46 or newer. git is a system prerequisite hashd shells out to for every
# project op (worktrees, commits, merges) -- the installer checks for it but,
# like a C library or coreutils, never bundles or installs it. The commands are
# the ones docs/INSTALL.md ("Install git 2.46 or newer by platform") gives,
# word for word. A Mac without Homebrew is first told how to install it. On
# Linux, /etc/os-release names the distribution: the best-effort Ubuntu 24.04
# and Debian 12 get their own commands, a supported one (Arch, Ubuntu 26.04,
# Fedora) its package manager's line, and any other the generic line, because
# its own packages may lack git 2.46 and reinstalling them would be refused
# again. Without an os-release the package manager decides, in the probe order
# browser_package_manager (scripts/install-tools.sh) repeats.
GIT_OS_RELEASE=/etc/os-release
git_install_hint() {
    local os_id="" os_version=""
    if [ "$PLATFORM" = "macosx" ]; then
        if ! command -v brew &>/dev/null; then
            echo '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
            if [ "${MACHINE:-}" = aarch64 ]; then
                echo 'eval "$(/opt/homebrew/bin/brew shellenv)"'
            else
                echo 'eval "$(/usr/local/bin/brew shellenv)"'
            fi
        fi
        echo "brew install git"
        return
    fi
    if [ -r "$GIT_OS_RELEASE" ]; then
        os_id="$(. "$GIT_OS_RELEASE" && printf '%s' "${ID:-}")"
        os_version="$(. "$GIT_OS_RELEASE" && printf '%s' "${VERSION_ID:-}")"
    fi
    case "$os_id/$os_version" in
        ubuntu/24.04)
            echo "sudo apt-get update && sudo apt-get install -y software-properties-common"
            echo "sudo add-apt-repository ppa:git-core/ppa"
            echo "sudo apt update && sudo apt install git"
            return
            ;;
        debian/12)
            echo "sudo apt-get update && sudo apt-get install -y build-essential gettext libcurl4-gnutls-dev libexpat1-dev libssl-dev zlib1g-dev"
            echo "curl -fsSL https://www.kernel.org/pub/software/scm/git/git-2.56.1.tar.gz | tar -xz"
            echo "cd git-2.56.1 && make prefix=/usr/local NO_TCLTK=YesPlease all && sudo make prefix=/usr/local NO_TCLTK=YesPlease install"
            return
            ;;
        /*|arch/*|ubuntu/26.04|fedora/*) ;;
        *)
            echo "$GIT_GENERIC_HINT"
            return
            ;;
    esac
    if command -v apt-get &>/dev/null; then
        echo "sudo apt-get install -y git"
    elif command -v dnf &>/dev/null; then
        echo "sudo dnf install -y git"
    elif command -v pacman &>/dev/null; then
        echo "sudo pacman -S --noconfirm git"
    elif command -v zypper &>/dev/null; then
        echo "sudo zypper install -y git"
    elif command -v apk &>/dev/null; then
        echo "sudo apk add git"
    else
        echo "$GIT_GENERIC_HINT"
    fi
}
GIT_GENERIC_HINT="Install Git 2.46 or newer from your distribution's backports or from source: https://git-scm.com/downloads/linux"

# rc_targets: the shell rc files the installer manages (PATH + completions).
# Always ~/.bashrc (bash). macOS Terminal runs zsh and never sources ~/.bashrc,
# so include ~/.zshrc on macOS -- and on Linux too when the login shell is zsh.
# Without this the freshly installed hashd/wf entry points and the bundled tools
# never land on the zsh PATH, and `hashd`/`wf` read as command-not-found.
# rc_targets: every file that should carry the PATH snippet.
#
# ~/.bashrc covers interactive shells, and most distro bashrc files return
# early for non-interactive ones -- so a plain `ssh host 'hashd ...'` sees
# none of it. ~/.profile / ~/.zprofile cover LOGIN shells, which is what
# `ssh host bash -lc '...'` and desktop sessions get. Between them the
# remaining gap is a non-login non-interactive shell, which no file can
# reach portably; the closing note tells the operator what to do there
# instead of pretending it is covered.
# bash_login_profile names the file a login bash actually reads: the first
# existing of ~/.bash_profile, ~/.bash_login, ~/.profile -- bash consults one
# and stops. Writing ~/.profile unconditionally misses any box that has a
# ~/.bash_profile which does not source it.
bash_login_profile() {
    for candidate in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        if [ -f "$candidate" ]; then
            printf '%s\n' "$candidate"
            return
        fi
    done
    printf '%s\n' "$HOME/.profile"
}

rc_targets() {
    printf '%s\n' "$HOME/.bashrc"
    printf '%s\n' "$(bash_login_profile)"
    case "${SHELL:-}" in
        *zsh*) printf '%s\n' "$HOME/.zshrc"; printf '%s\n' "$HOME/.zprofile"; return ;;
    esac
    if [ "${PLATFORM:-}" = "macosx" ]; then
        printf '%s\n' "$HOME/.zshrc"
        printf '%s\n' "$HOME/.zprofile"
    fi
}

# ensure_dir_on_path: put DIR on PATH for the rest of this run and persist it
# into every rc_targets file, keyed by MARKER so re-runs don't duplicate. Used
# for the entry-points dir (~/.local/bin -- uv/pipx wire it for bash but not
# reliably for zsh) and the bundled-tools dir (~/.hashd/tools/bin).
ensure_dir_on_path() {
    local dir="$1" marker="$2" rc
    mkdir -p "$dir"

    # Make it effective for the rest of this install run too.
    case ":$PATH:" in
        *":$dir:"*) ;;
        *) export PATH="$dir:$PATH" ;;
    esac

    while IFS= read -r rc; do
        mkdir -p "$(dirname "$rc")"
        touch "$rc"
        if grep -qF "$marker" "$rc"; then
            continue
        fi
        if [[ -s "$rc" ]]; then
            printf '\n' >> "$rc"
        fi
        # Guarded rather than a bare export: the snippet now lives in both
        # an rc and a profile, and an interactive login shell sources both.
        printf '%s\ncase ":$PATH:" in *":%s:"*) ;; *) export PATH="%s:$PATH" ;; esac\n' \
            "$marker" "$dir" "$dir" >> "$rc"
    done < <(rc_targets)
}

# ensure_tools_dir_on_path: persist the bundled-tools dir (~/.hashd/tools/bin,
# honoring $HASHD_TOOLS_DIR) onto PATH. install-tools.sh drops gitleaks,
# git-delta and ripgrep there; without this they resolve for hashd's tools-dir-aware code
# but not as bare `gitleaks`/`delta` on the user's own PATH.
ensure_tools_dir_on_path() {
    ensure_dir_on_path "${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}" \
        "# hashd tools dir (managed by hashd install scripts)"
}

# install_completions: wire shell completions into each rc_targets file, per
# shell -- bash rc gets `completion bash`, zsh rc gets `completion zsh` (which
# cobra emits as a compdef script, so it needs compinit first). ~/.zprofile is
# the one exception: it gets only the strip pass, never a block. Every
# interactive zsh reads ~/.zshrc, and a login shell that also sources
# ~/.zprofile would run compinit and the three completion commands twice in
# each new window. A ~/.zprofile that does not exist is not created just to be
# stripped. Replace the managed block on each run and remove the bash
# block an older installer wrote into ~/.zprofile.
# Each source line is guarded by `command -v` so a login shell never errors when
# the binary is transiently absent (mid-upgrade, cleaned build, moved checkout):
# the completion is skipped, not shouted about on every prompt.
install_completions() {
    local rc tmp block

    while IFS= read -r rc; do
        if [[ "$rc" == *.zprofile && ! -f "$rc" ]]; then
            continue
        fi
        mkdir -p "$(dirname "$rc")"
        touch "$rc"
        tmp="$(mktemp)"

        # Strip the prior managed block.
        # Use grep, not awk: minimal images ship coreutils (grep) but not always
        # gawk. grep -v exits 1 when every line is filtered out, which is not an
        # error here, so guard with `|| true`.
        grep -vE \
            -e '^[[:space:]]*# hashd/wf completions \(managed by .* drop after v1\.0 once everyone has migrated\)[[:space:]]*$' \
            -e '^[[:space:]]*autoload -Uz compinit && compinit -u[[:space:]]*$' \
            -e '^[[:space:]]*command -v (hashd|wf|ha) >/dev/null 2>&1 && source[[:space:]]+<\((hashd|wf|ha) completion (bash|zsh)\)[[:space:]]*$' \
            -e '^[[:space:]]*\[ -n "\$\{BASH_VERSION:-\}" \] && command -v (hashd|wf|ha) >/dev/null 2>&1 && eval "\$\((hashd|wf|ha) completion bash\)"[[:space:]]*$' \
            "$rc" > "$tmp" || true
        mv "$tmp" "$rc"

        case "$rc" in
            *.zprofile)
                # Stripped only, never written; see the header comment.
                continue
                ;;
            *.zshrc)
                # cobra's zsh completion is a compdef script; compinit must have
                # run for it to register. compinit is safe to re-run (-u skips
                # the insecure-directory prompt in a non-interactive rc).
                block=$'autoload -Uz compinit && compinit -u\ncommand -v hashd >/dev/null 2>&1 && source <(hashd completion zsh)\ncommand -v wf >/dev/null 2>&1 && source <(wf completion zsh)\ncommand -v ha >/dev/null 2>&1 && source <(ha completion zsh)'
                ;;
            *)
                # A bash rc may be ~/.profile, which a plain sh login reads
                # too: each line is sh syntax and runs only under bash.
                block=$'[ -n "${BASH_VERSION:-}" ] && command -v hashd >/dev/null 2>&1 && eval "$(hashd completion bash)"\n[ -n "${BASH_VERSION:-}" ] && command -v wf >/dev/null 2>&1 && eval "$(wf completion bash)"\n[ -n "${BASH_VERSION:-}" ] && command -v ha >/dev/null 2>&1 && eval "$(ha completion bash)"'
                ;;
        esac
        if [[ -s "$rc" ]]; then
            printf '\n' >> "$rc"
        fi
        printf '%s\n%s\n' "$COMPLETION_MARKER" "$block" >> "$rc"
    done < <(rc_targets)
}

# Print the first semver in the input. Anchored to the FIRST match, not the
# last: tools print their own version first and may append build metadata that
# is itself a semver -- e.g. `tea --version` emits
# "Version: 0.14.1  golang: 1.26.3  go-sdk: v0.25.1", and a greedy last-match
# would wrongly read the go-sdk version as the tool version.
extract_semver() {
    grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

warn_external_tools() {
    echo "WARN: external tool install skipped ($1)."
    echo "      This step vendors gitleaks, git-delta, ripgrep, and the forge CLIs (gh, glab, bkt, tea)."
    echo "      Without them: the merge secret-scan and your forge's features will not work."
    echo "      Fix: re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)} once the fetch succeeds."
}

# url_host <url>: the host of a URL's authority -- after the scheme, before
# any path, query or fragment, without user info, port or IPv6 brackets.
url_host() {
    local authority="${1#*://}"
    authority="${authority%%[/?#]*}"
    authority="${authority##*@}"
    case "$authority" in
        \[*\]*) authority="${authority#\[}"; printf '%s' "${authority%%\]*}" ;;
        *) printf '%s' "${authority%%:*}" ;;
    esac
}

# loopback_url <url>: true when the URL's host (url_host) is a loopback name
# or address: localhost, ::1, or any IPv4 address in 127.0.0.0/8.
loopback_url() {
    local host
    host="$(url_host "$1")"
    case "$host" in
        localhost | ::1) return 0 ;;
        127.*) [ -z "${host//[0-9.]/}" ] && return 0 ;;
    esac
    return 1
}

# remote_server_paired: true for a runner profile or when HASHD_SERVER_URL names
# a non-loopback server. Such a client has no local server to own. It still
# gets the browser runtime, like every other machine.
remote_server_paired() {
    [ ! -f "$OPS_ROOT/runner-profile.json" ] || return 0
    [ -n "${HASHD_SERVER_URL:-}" ] && ! loopback_url "$HASHD_SERVER_URL"
}

# OWNER_BOOTSTRAP_SERVER: the target both installers give their owner add
# (--server, which outranks HASHD_SERVER_URL and the saved connection). Port 0
# is a local address no server can listen at, so `admin user add` writes the
# owner into the fresh $OPS_ROOT without asking any server, even one that is
# running (the installation being replaced) or starts meanwhile; if that root
# already has a user, the add is refused. It never creates an ordinary user
# anywhere.
OWNER_BOOTSTRAP_SERVER=http://127.0.0.1:0

# provision_local_owner <hashd> <email> [name]: create the first owner of
# $OPS_ROOT's fresh server database with `admin user add`, pinned to
# OWNER_BOOTSTRAP_SERVER, leaving its output in OWNER_OUTPUT. It runs before
# the replacement listener starts: a server still running from another root
# keeps running until the later restart stops it, and is never asked.
provision_local_owner() {
    local bin="$1" email="$2" name="${3:-}"
    if [ -n "$name" ]; then
        OWNER_OUTPUT="$(HASHD_OPS_ROOT="$OPS_ROOT" "$bin" admin user add "$email" --name "$name" --server "$OWNER_BOOTSTRAP_SERVER" </dev/null 2>&1)"
    else
        OWNER_OUTPUT="$(HASHD_OPS_ROOT="$OPS_ROOT" "$bin" admin user add "$email" --server "$OWNER_BOOTSTRAP_SERVER" </dev/null 2>&1)"
    fi
}

# client_match_gate: under a remote upgrade or automatic client match, hashd
# runs with HASHD_CLIENT_MATCH_GATE naming the descriptor it asks on and the
# one it answers on, ask that hashd to read the server's authorization again
# now that preparation is done, before anything is replaced. Stop, with
# nothing replaced, unless it answers go: it reports the refusal itself.
client_match_gate() {
    [ -n "${HASHD_CLIENT_MATCH_GATE:-}" ] || return 0
    local ask reply answer=""
    read -r ask reply <<<"$HASHD_CLIENT_MATCH_GATE"
    printf 'ready\n' >&"$ask"
    read -r answer <&"$reply" || true
    if [ "$answer" != go ]; then
        # Nothing is replaced, so this attempt's snapshot of the previous
        # build (hashd_install_preserve) is not needed.
        [ -z "${PREVIOUS_LOCATION:-}" ] || rm -rf "$PREVIOUS_LOCATION"
        printf '\nNothing was replaced: the server no longer authorizes this match.\n' >&2
        exit 1
    fi
}

# verify_release_tag <tag>: return when <tag> is a published release of $REPO;
# otherwise stop the install with a Diagnostic. Runs before anything is
# downloaded and never substitutes another release. Asks github.com, like the
# latest-release redirect, to stay clear of the api.github.com 60/hr
# unauthenticated cap. Deliberately not the /releases/tag/<tag> page: GitHub
# serves it for a bare git tag with no release too. Only a published release
# answers its client-wheel download URL with a redirect off github.com, to the
# asset's storage. Redirects that stay on https://github.com/ are followed one
# request at a time: GitHub answers a renamed or transferred repository (as
# codr1/hashd-code now is) with a 301 to its new name, and the release answer
# comes from there. The redirect to storage is never followed, so no asset
# body is downloaded. Without curl -L, each hop is read by hand; a chain that
# never leaves github.com within the hop bound is a failed lookup.
verify_release_tag() {
    local tag="$1" code="invalid" rc=0 url next="" out hops=0
    # Only a name a release tag can have goes into the URL: curl resolves ".."
    # and a "/" would name another github.com path.
    if [[ "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
        url="https://github.com/$REPO/releases/download/$tag/hashd_client-${tag#v}-py3-none-any.whl"
        while :; do
            # No -f: an HTTP 404 exits 0 with code 404, so any non-zero exit
            # is a failed request (network, DNS, TLS) and is reported as one,
            # never read as an answer about the release.
            out="$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$url" 2>/dev/null)" || rc=$?
            if [ "$rc" != 0 ]; then
                code="curl exit $rc"
                break
            fi
            read -r code next <<<"$out" || true
            case "$next" in
                https://github.com/*) ;;
                *) break ;;
            esac
            hops=$((hops + 1))
            if [ "$hops" -ge 5 ]; then
                code="redirect chain on github.com did not end after $hops hops"
                break
            fi
            url="$next"
        done
    fi
    case "$code" in
        302) return 0 ;;
        404|invalid)
            local rerun_tag="curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash -s -- --version <tag>"
            [ "${WITHOUT_BROWSER:-0}" != 1 ] || rerun_tag+=" --without-browser"
            [ "${WITHOUT_SERVICE:-0}" != 1 ] || rerun_tag+=" --without-service"
            [ "${WITHOUT_START:-0}" != 1 ] || rerun_tag+=" --without-start"
            die "$tag is not a published hashd release" \
                "install.release_not_found" \
                "github.com/$REPO has no release tagged $tag.\nThe installer installs only the release it is asked for and never falls back to the latest one.\nNothing has been downloaded or installed." \
                "Pick a release tag, as published (for example v0.12.0), from https://github.com/$REPO/releases" \
                "Then re-run: $rerun_tag"
            ;;
        *)
            die "No hashd release found" \
                "install.release_lookup" \
                "Could not read release $tag from github.com/$REPO.\nThis usually means no network access or GitHub is unreachable." \
                "Check connectivity, then re-run: $INSTALL_RERUN" \
                "Or browse releases manually: https://github.com/$REPO/releases"
            ;;
    esac
}

# Use the release's inventory. A failed download never makes a listed wheel optional.
release_extras() {
    local digest name rest tui=""
    CONNECTORS=()
    CONSTRAINTS=""
    while read -r digest name rest; do
        [[ "$digest" =~ ^[[:xdigit:]]{64}$ && -z "$rest" ]] || return 1
        case "$name" in
            "$TUI_WHEEL") tui=listed ;;
            "hashd-constraints-$VERSION.txt") CONSTRAINTS="$name" ;;
            hashd_connector_*-"$VERSION"-py3-none-any.whl)
                [[ "$name" =~ ^hashd_connector_[a-z0-9_]+-[a-zA-Z0-9.-]+-py3-none-any.whl$ ]] || return 1
                CONNECTORS+=("$name") ;;
        esac
    done < "$WORK_DIR/SHA256SUMS.txt"
    # Reject an empty, truncated or wrong release list.
    [ -n "$tui" ] && [ "${#CONNECTORS[@]}" -gt 0 ]
}

# hashd_install_service <hashd>: register this machine's server as its user
# service, run immediately before the installer's closing restart so that
# restart runs the server under it. Shared by install.sh and setup.sh.
# Skipped with --without-service (WITHOUT_SERVICE=1), which leaves the host as
# before, and on a box paired to a remote server, which has no server to run.
# Deliberately not remote_server_paired: a non-loopback HASHD_SERVER_URL may
# name this machine's own address. hashd decides whether this machine hosts
# its configured server, from HASHD_SERVER_URL or its saved connection, and
# otherwise refuses with start.remote_target, read from the Diagnostic's
# source tag as the restart refusals below are.
# Root is skipped too: hashd service install refuses to install a user
# service for root (usersvc.root), that refusal has no fix inside the
# installer, and a service for root is out of scope.
# Linux without systemd (outside WSL2) is skipped as well: hashd service
# install refuses with usersvc.no_systemd, the machine has no user service
# manager to register with, and the operator keeps `hashd start
# --foreground` running under the machine's own supervisor instead.
# Any other failure (a step that needs an administrator or a machine setting)
# returns non-zero, so under set -e the installer stops here with its
# Diagnostic, before the restart, and the running server is left untouched.
hashd_install_service() {
    local output status
    if [ "${WITHOUT_SERVICE:-0}" = 1 ]; then
        note "Server service: not registered (skipped at the operator's request via --without-service)"
        return 0
    fi
    output="$("$1" service install </dev/null 2>&1)" && status=0 || status=$?
    if [ "$status" = 0 ]; then
        # Every caller restarts hashd next, under the service: the command's
        # own line on how to start it there (`hashd restart` or `hashd start`)
        # would tell the person to do what the installer is about to do.
        printf '%s\n' "$output" | grep -v -e '^A hashd-server is running now; run `hashd restart`' -e '^Run `hashd start` to start it' || :
        return 0
    fi
    if printf '%s\n' "$output" | grep -Eq '^[[:space:]]*--> start\.remote_target[[:space:]]*$'; then
        note "Server service: not registered (the configured server is on another machine)"
        return 0
    fi
    if printf '%s\n' "$output" | grep -Eq '^[[:space:]]*--> usersvc\.root[[:space:]]*$'; then
        note "Server service: not registered (the installer ran as root, and nothing hashd installs runs as root)"
        return 0
    fi
    if printf '%s\n' "$output" | grep -Eq '^[[:space:]]*--> usersvc\.no_systemd[[:space:]]*$'; then
        note "Server service: not registered (this machine does not run systemd; keep 'hashd start --foreground' running with its own service manager)"
        return 0
    fi
    printf '%s\n' "$output" >&2
    return "$status"
}

# install.sh's exit status when the browser runtime was wanted and this run
# could not install it. die and usage exit 1, and set -e passes on the hashd
# CLI's own statuses (1, 2, 6, 10, 130, 253), so a script can tell this outcome
# apart.
BROWSER_MISSING_EXIT=75

# The browser install outcome record install-tools.sh writes into its tools
# dir (BROWSER_INSTALL_STATUS there; `hashd doctor` reads it). Named here
# rather than by sourcing install-tools.sh: it is fetched standalone and its
# entry point runs when sourced.
BROWSER_INSTALL_STATUS=".browser-install-status"

# browser_install_record: the outcome record's path.
browser_install_record() {
    printf '%s/%s\n' "${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}" "$BROWSER_INSTALL_STATUS"
}

# record_browser_install_failure <reason> records a failure that kept
# install-tools.sh from running, for `hashd doctor`. Twin of install-tools.sh's
# write_browser_install_status, which is not available when its script could
# not be downloaded; TestInstallSHBrowserRuntimeOutcome reads the result back
# through doctor's reader. The record is replaced in one rename.
record_browser_install_failure() {
    local file staged
    file="$(browser_install_record)"
    if ! mkdir -p "$(dirname "$file")" || ! staged="$(mktemp "$file.XXXXXX")"; then
        echo "WARN: could not record the browser install outcome in $file; hashd doctor will not show it."
        return 0
    fi
    if ! printf 'outcome=failed\nreason=%s\n' "$1" >"$staged" || ! chmod 644 "$staged" || ! mv -f "$staged" "$file"; then
        rm -f "$staged"
        echo "WARN: could not record the browser install outcome in $file; hashd doctor will not show it."
    fi
}

# browser_install_status <file> <key> prints the recorded value of key, nothing
# when the key is absent. Same format as install-tools.sh's
# read_browser_install_status: one key=value per line.
browser_install_status() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "$2="*) printf '%s\n' "${line#"$2="}"; return 0 ;;
        esac
    done <"$1"
}

# hashd_launcher: the installed hashd entry point: pipx's on a machine moved
# from pipx at this upgrade (PIPX_HASHD), uv's otherwise.
hashd_launcher() {
    if [ "${PIPX_HASHD:-0}" = 1 ]; then
        printf '%s\n' "${PIPX_BIN_DIR:-$HOME/.local/bin}/hashd"
    else
        printf '%s\n' "${UV_TOOL_BIN_DIR:-$HOME/.local/bin}/hashd"
    fi
}

# fetch_install_tools <base url>: fetch the selected release's install-tools.sh
# into $WORK_DIR, once per release install_release installs. A failure that keeps it from running is kept in
# BROWSER_INSTALL_FAILURE, recorded for doctor unless the browser was skipped,
# and stops the install.
fetch_install_tools() {
    local base_url="$1"
    [ ! -f "$WORK_DIR/scripts/install-tools.sh" ] || return 0
    mkdir -p "$WORK_DIR/scripts"
    if ! curl --fail --silent --location \
        --retry 3 --retry-delay 2 \
        --connect-timeout 10 --max-time 60 \
        "$base_url/scripts/install-tools.sh" -o "$WORK_DIR/scripts/install-tools.sh" 2>/dev/null; then
        BROWSER_INSTALL_FAILURE="install-tools.sh could not be downloaded from $base_url/scripts/install-tools.sh"
        warn_external_tools "could not download installer script"
        if [ "${WITHOUT_BROWSER:-0}" != 1 ]; then
            record_browser_install_failure "$BROWSER_INSTALL_FAILURE"
        fi
        die "Code tools could not be verified" "install.cbm" \
            "$BROWSER_INSTALL_FAILURE" "Restore access to the release, then re-run: $INSTALL_RERUN"
    fi
}

# install_browser <base url> <os> <arch>: fetch the selected release's
# install-tools.sh and browser lock files into $WORK_DIR and run its browser
# leg. dist/install.sh runs it before it replaces the installed hashd and its
# tools. Under --without-browser (WITHOUT_BROWSER=1) it does nothing. A lock
# fetch failure that keeps the browser from installing is kept in
# BROWSER_INSTALL_FAILURE. install-tools.sh copies this run's outcome to
# BROWSER_INSTALL_RESULT, private to this run: concurrent installers share the
# tools dir's record, so it may be another's. A release whose install-tools.sh
# predates the `browser` subcommand refuses it (exit 2, no outcome recorded);
# BROWSER_LEG_DEFERRED then leaves the browser to install_external_tools' run.
# When the browser is installed but cannot start, browser_start_check offers
# `hashd browser setup` or stops the install here.
install_browser() {
    local base_url="$1" tools_os="$2" tools_arch="$3" browser_lock
    BROWSER_INSTALL_FAILURE= BROWSER_INSTALL_RESULT="$WORK_DIR/browser-install-result" BROWSER_LEG_DEFERRED=0 BROWSER_SETUP_RAN=0 BROWSER_SETUP_DIR=
    remove_stale_browser_setup_dirs
    [ "${WITHOUT_BROWSER:-0}" != 1 ] || return 0
    step "Installing the browser runtime"
    fetch_install_tools "$base_url"
    if [ "${REMOTE_TOOLS_PREPARED:-0}" = 1 ] && ! grep -q HASHD_BROWSER_PREPARE_DIR "$WORK_DIR/scripts/install-tools.sh"; then
        die "Use a release that supports protected browser preparation" install.browser_start \
            "This release's browser installer cannot prepare without changing the live runtime. Nothing was replaced." \
            "Ask the server operator to publish a release with protected browser preparation, then retry hashd upgrade."
    fi
    mkdir -p "$WORK_DIR/vendor/playwright"
    for browser_lock in package.json package-lock.json; do
        if ! curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
            "$base_url/vendor/playwright/$browser_lock" \
            -o "$WORK_DIR/vendor/playwright/$browser_lock"; then
            BROWSER_INSTALL_FAILURE="${BROWSER_INSTALL_FAILURE:+$BROWSER_INSTALL_FAILURE; }the browser lock file $browser_lock could not be downloaded from $base_url/vendor/playwright/$browser_lock"
            warn_external_tools "could not download browser lock $browser_lock; browser installation will report unavailable"
        fi
    done
    install_browser_leg "$tools_os" "$tools_arch"
    browser_start_check "$tools_os" "$tools_arch"
    if [ "${REMOTE_TOOLS_PREPARED:-0}" = 1 ] && { [ ! -f "$BROWSER_INSTALL_RESULT" ] ||
        [ "$(browser_install_status "$BROWSER_INSTALL_RESULT" outcome)" != succeeded ]; }; then
        die "Prepare the browser before replacing hashd" install.browser_start \
            "${BROWSER_INSTALL_FAILURE:-The staged browser did not pass its installation and start checks.} Nothing was replaced." \
            "Resolve the browser installer failure above, then retry hashd upgrade."
    fi
}

# install_browser_leg <os> <arch>: one run of the fetched install-tools.sh's
# browser leg, whose outcome alone is then in BROWSER_INSTALL_RESULT.
install_browser_leg() {
    local status=0
    rm -f "$BROWSER_INSTALL_RESULT"
    # The setup hint names the entry point the wheel install is about to write.
    # Its link is deliberately not followed: before the install it may point
    # into a previous uv/pipx environment.
    HASHD_BROWSER_PREPARE_DIR="${REMOTE_BROWSER_PREPARE_DIR:-}" HASHD_PACKAGE_BIN_DIR="$(dirname "$(hashd_launcher)")" HASHD_BROWSER_INSTALL_RESULT="$BROWSER_INSTALL_RESULT" HASHD_TOOLS_OS="$1" HASHD_TOOLS_ARCH="$2" bash "$WORK_DIR/scripts/install-tools.sh" browser || status=$?
    if [ "$status" = 2 ] && [ ! -f "$BROWSER_INSTALL_RESULT" ]; then
        BROWSER_LEG_DEFERRED=1
    elif [ "$status" != 0 ]; then
        warn_external_tools "installer script failed"
    fi
}

# remove_stale_browser_setup_dirs: remove the BROWSER_SETUP_DIRs earlier runs
# left in the tools dir, which only a run that was killed does. A live run's
# is kept: its name carries the process id of the run that owns it.
remove_stale_browser_setup_dirs() {
    local dir pid
    for dir in "${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}"/.browser-setup.*; do
        [ -d "$dir" ] || continue
        pid="${dir##*/.browser-setup.}"
        pid="${pid%%.*}"
        case "$pid" in
            ''|*[!0-9]*) ;;
            *) ! kill -0 "$pid" 2>/dev/null || continue ;;
        esac
        rm -rf "$dir"
    done
}

# remove_browser_setup_dir: remove this run's BROWSER_SETUP_DIR, if any.
remove_browser_setup_dir() {
    [ -z "$BROWSER_SETUP_DIR" ] || rm -rf "$BROWSER_SETUP_DIR"
    BROWSER_SETUP_DIR=
}

# extract_release_hashd <wheel> <version> <dest>: copy the hashd of release
# <version> out of its core <wheel> to <dest> and make it executable, with the
# Python already resolved for the install, or uv's. Returns non-zero on
# failure, with the cause on stdout/stderr for the caller to report.
extract_release_hashd() {
    "$UV_BIN" run --no-project --python 3.11 python - "$1" "hashd-$2.data/data/bin/hashd" "$3" <<'PY' || return
import shutil
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as wheel, wheel.open(sys.argv[2]) as source, open(sys.argv[3], 'wb') as target:
    shutil.copyfileobj(source, target)
PY
    chmod 755 "$3"
}

# release_probe_failed <hashd> <cause>: stop the install, with nothing
# replaced, because the release's hashd at <hashd> could not be extracted or
# run to answer what the installer asked it (check_release_upgrade, and
# plan_upgrade's `help restart`). <cause> is what the attempt printed.
release_probe_failed() {
    die "Could not ask the release whether it can upgrade this machine" "install.upgrade_check" \
        "The release's hashd, which checks whether it can upgrade the databases in $OPS_ROOT, could not be extracted to $1 and run.\nCause: ${2//\\/\\\\}\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
        "If $WORK_DIR is on a filesystem mounted noexec, point TMPDIR at a directory that allows running programs." \
        "Correct the reported error, then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}."
}

# check_release_upgrade <wheel> <version> [<stdout file> <stderr file>]:
# before anything is replaced, ask release <version>, from its core <wheel>,
# whether it can upgrade this machine's databases in $OPS_ROOT, through its own
# `hashd internal upgrade-check`, which only reads them. The upgrade rule stays
# in the release: this script compares no versions. On a refusal the release's
# Diagnostic is already on screen, as the release rendered it, and the
# release's exit status is returned to the caller, with nothing replaced. Given
# the two files, the check writes its stdout and stderr there instead, for
# plan_upgrade to read; they are written only when the check runs.
# Whether this machine runs the server whose databases restart migrates is
# also the release's answer (restart's hostsServer), as is a fresh machine.
#
# A release published before this check (v0.11.1 and earlier, reached with
# --version) has no upgrade-check and installs as it always has. Deliberately
# not detected from the check's failure: such a release runs its schema gate
# before cobra sees the unknown word, so an ordinary pending upgrade fails
# with the gate's refusal, not an unknown command. `help` passes every
# release's gate, and only a release that has the command prints its usage
# line ("hashd internal upgrade-check [flags]"). Only a help that answered
# (exit 0) without that line identifies such a release: a help that did not
# run (an unrunnable binary, a noexec temporary directory) proves nothing,
# and stops the install like a failed extraction.
check_release_upgrade() {
    local hashd="$WORK_DIR/hashd" out status=0
    if ! out="$(extract_release_hashd "$1" "$2" "$hashd" 2>&1)" ||
        ! out="$("$hashd" help internal upgrade-check </dev/null 2>&1)"; then
        release_probe_failed "$hashd" "$out"
    fi
    case "$out" in
        *"internal upgrade-check"*) ;;
        *) return 0 ;;
    esac
    if [ -n "${3:-}" ]; then
        HASHD_OPS_ROOT="$OPS_ROOT" "$hashd" internal upgrade-check </dev/null >"$3" 2>"$4" || status=$?
    else
        HASHD_OPS_ROOT="$OPS_ROOT" "$hashd" internal upgrade-check </dev/null || status=$?
    fi
    return "$status"
}

# stage_browser_setup_hashd <tools dir>: stage what `hashd browser setup`
# runs from: the release's hashd, extracted from $WHEEL (the installed hashd,
# if any, is the previous release's and may lack the command), and this
# run's browser record, which setup reads through HASHD_BROWSER_INSTALL_RESULT
# rather than the tools dir's shared record, which a concurrent installer may
# replace at any time. Both go into BROWSER_SETUP_DIR, a directory under the
# tools dir, named for this run's process id, that this invocation creates and
# removes once its browser step ends, whether the browser starts or the run
# stops: concurrent installers, of this release or another, each run their
# own. Uses the Python already resolved for the install, or uv's.
stage_browser_setup_hashd() {
    local dest cause
    if [ -z "$BROWSER_SETUP_DIR" ]; then
        cause="$(mktemp -d "$1/.browser-setup.$$.XXXXXX" 2>&1)" || DIE_STATUS="$BROWSER_MISSING_EXIT" die \
            "Could not stage hashd for browser setup" "install.browser_setup" \
            "The browser is installed but cannot start, and no directory for the release's hashd, which runs \`hashd browser setup\`, could be created in $1.\nCause: ${cause//\\/\\\\}\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
            "Correct the reported error, then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}."
        BROWSER_SETUP_DIR="$cause"
    fi
    # Renamed into place: setup, as root, may have rewritten the previous copy.
    if ! cause="$(cp "$BROWSER_INSTALL_RESULT" "$BROWSER_SETUP_DIR/record.new" 2>&1 &&
        mv -f "$BROWSER_SETUP_DIR/record.new" "$BROWSER_SETUP_DIR/record" 2>&1)"; then
        remove_browser_setup_dir
        DIE_STATUS="$BROWSER_MISSING_EXIT" die "Could not stage hashd for browser setup" "install.browser_setup" \
            "The browser is installed but cannot start, and this run's browser record, which \`hashd browser setup\` reads, could not be copied to $BROWSER_SETUP_DIR/record.\nCause: ${cause//\\/\\\\}\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
            "Correct the reported error, then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}."
    fi
    dest="$BROWSER_SETUP_DIR/hashd"
    [ ! -x "$dest" ] || return 0
    if cause="$(extract_release_hashd "$WHEEL" "$VERSION" "$dest" 2>&1)"; then
        return 0
    fi
    remove_browser_setup_dir
    DIE_STATUS="$BROWSER_MISSING_EXIT" die "Could not stage hashd for browser setup" "install.browser_setup" \
        "The browser is installed but cannot start, and the release's hashd, which runs \`hashd browser setup\`, could not be extracted to $dest.\nCause: ${cause//\\/\\\\}\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
        "Correct the reported error, then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}."
}

# browser_start_check <os> <arch>: after the browser leg, stop or offer
# setup when this run's record says the installed browser cannot start
# (kind libraries, sandbox, sandbox_refused or root). Any other outcome carries on, for
# browser_runtime_outcome to report. For libraries and sandbox it shows the
# `hashd browser setup` command, run under sudo as shown: absolute paths,
# HASHD_TOOLS_DIR and this run's staged record in HASHD_BROWSER_INSTALL_RESULT,
# since sudo resets the environment. With sudo on PATH and
# --yes, or a yes on the terminal (/dev/tty: `curl | bash` keeps stdin busy),
# it runs exactly that command, at most once per invocation, then runs the
# browser leg again. Otherwise, and always for root and sandbox_refused, which
# setup cannot fix, it stops with BROWSER_MISSING_EXIT before anything is
# replaced. Without sudo, which setup runs under, it offers nothing. A stop
# setup could fix shows this attempt's command; the browser step ends here
# either way, and with it the staged setup hashd and record that command names.
browser_start_check() {
    local result="$BROWSER_INSTALL_RESULT" kind reason tools setup command answer="" status=0 help
    [ -f "$result" ] || return 0
    if [ "$(browser_install_status "$result" outcome)" = succeeded ]; then
        remove_browser_setup_dir
        return 0
    fi
    kind="$(browser_install_status "$result" kind)"
    case "$kind" in libraries|sandbox|sandbox_refused|root) ;; *) remove_browser_setup_dir; return 0 ;; esac
    # The stop's own words say the browser cannot start; the reason says why.
    reason="$(browser_install_status "$result" reason)"
    reason="${reason#the browser cannot start: }"
    # Every kind here is named: the reason and its next step say it, and the
    # browser's own output stays in the record for `hashd doctor`.
    if [ "$kind" = root ]; then
        help=("Run hashd as an ordinary user: re-run this installer as that user${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}, not as root." \
            "hashd never turns the browser's sandbox off, and \`hashd browser setup\` cannot change this.")
    elif [ "$kind" = sandbox_refused ]; then
        help=("Find out why this system refuses the browser's sandbox (Chromium reports \"No usable sandbox\"), allow it, then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}." \
            "AppArmor does not restrict user namespaces here, so \`hashd browser setup\` cannot change this, and hashd never turns the sandbox off.")
    else
        tools="$(hashd_install_path "${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}")"
        stage_browser_setup_hashd "$tools"
        setup="$BROWSER_SETUP_DIR/hashd"
        printf -v command 'sudo HASHD_TOOLS_DIR=%q HASHD_BROWSER_INSTALL_RESULT=%q %q browser setup' "$tools" "$BROWSER_SETUP_DIR/record" "$setup"
        help=()
        if ! command -v sudo >/dev/null 2>&1; then
            help=("Install sudo and allow this user to use it: \`hashd browser setup\` runs with root through sudo.")
        elif [ "$BROWSER_SETUP_RAN" != 1 ]; then
            if [ "${ASSUME_YES:-0}" = 1 ]; then
                answer=yes
            elif { : </dev/tty; } 2>/dev/null; then
                printf '\nThe browser cannot start: %s\nThe installer can fix this by running:\n  %s\nRun it now? [Y/n] ' "$reason" "$command" >/dev/tty
                # Enter runs it; a read that ends without an answer declines.
                if IFS= read -r answer </dev/tty; then
                    [ -n "$answer" ] || answer=yes
                else
                    answer=no
                fi
            fi
        fi
        case "$(printf '%s' "$answer" | tr '[:upper:]' '[:lower:]')" in
            y|yes)
                BROWSER_SETUP_RAN=1
                step "Running: $command"
                if sudo HASHD_TOOLS_DIR="$tools" HASHD_BROWSER_INSTALL_RESULT="$BROWSER_SETUP_DIR/record" "$setup" browser setup; then
                    install_browser_leg "$1" "$2"
                    browser_start_check "$1" "$2"
                    return 0
                else
                    status=$?
                    reason="$reason; hashd browser setup failed (exit $status), its output is above"
                fi
                ;;
        esac
        # The staged hashd goes with this run, so the command shown no longer
        # runs as it stands: the remedy is the run that stages it again.
        # INSTALL_RERUN already ends in "-s -- <flags>" when flags were
        # preserved; otherwise --yes needs its own "-s --".
        local rerun_yes="$INSTALL_RERUN --yes"
        case "$INSTALL_RERUN" in
            *" -s -- "*) ;;
            *) rerun_yes="$INSTALL_RERUN -s -- --yes" ;;
        esac
        help+=("This attempt's setup command was: $command" \
            "Its staged hashd is removed as this run stops: re-run this installer with --yes ($rerun_yes), or answer yes when it asks, and it stages that command again and runs it with sudo.")
    fi
    remove_browser_setup_dir
    DIE_STATUS="$BROWSER_MISSING_EXIT" die "hashd's browser cannot start" "install.browser_start" \
        "Reason: ${reason//\\/\\\\}\n\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
        "${help[@]}"
}

# install_external_tools <base url> <os> <arch>: fetch the selected release's
# install-tools.sh into $WORK_DIR and run it for every tool but the browser,
# which install_browser has already handled, unless it deferred it.
install_external_tools() {
    local base_url="$1" tools_os="$2" tools_arch="$3" cbm_bin_dir tools_args=(--without-browser)
    if [ "${REMOTE_TOOLS_PREPARED:-0}" = 1 ]; then
        local tools="${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}" staged entry
        mkdir -p "$tools"
        staged="$(mktemp -d "$tools/.release.XXXXXX")"
        cp -Rp "$WORK_DIR/remote-tools/." "$staged/"
        rm -f "$staged/.browser-prepared-runtime"
        # Destination-local copies and rename preserve running executable
        # inodes (and macOS's fresh-inode signature-cache behaviour).
        for entry in "$staged"/* "$staged"/.[!.]*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            mv -f "$entry" "$tools/${entry##*/}"
        done
        rmdir "$staged"
        rm -f "$WORK_DIR/remote-tools/.browser-prepared-runtime"
        return
    fi
    mkdir -p "$WORK_DIR/vendor"
    fetch_install_tools "$base_url"
    if ! curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
        "$base_url/vendor/cbm.lock" -o "$WORK_DIR/vendor/cbm.lock"; then
        die "Code tools could not be verified" "install.cbm" \
            "The release's vendor/cbm.lock could not be downloaded." "Restore access to the release, then re-run: $INSTALL_RERUN"
    fi
    # The wheel already carries CBM beside hashd. Verify/repair that copy,
    # without downloading a second binary into the shared tools directory.
    cbm_bin_dir="$(dirname "$(hashd_install_path "$HASHD_BIN")")"
    # uv/pipx supply Python beside hashd; a bare host need not have python3.
    if ! PATH="$cbm_bin_dir:$PATH" bash "$WORK_DIR/scripts/install-tools.sh" cbm --dest "$cbm_bin_dir/codebase-memory-mcp"; then
        die "Code tools could not be installed" "install.cbm" \
            "The pinned codebase-memory-mcp binary could not be installed and verified." "Resolve the installer failure above, then re-run: $INSTALL_RERUN"
    fi
    [ "${BROWSER_LEG_DEFERRED:-0}" != 1 ] || tools_args=()
    # Empty HASHD_SERVER_URL: an install-tools.sh that predates the `browser`
    # subcommand skips the browser for a remote server, and every install
    # gets the browser unless --without-browser. A current one does not read it.
    # HASHD_RELEASE_TAG: hashd's gitleaks archives come from this same release.
    if ! PATH="$cbm_bin_dir:$PATH" HASHD_SERVER_URL= HASHD_RELEASE_TAG="${RELEASE_TAG:-}" HASHD_PACKAGE_BIN_DIR="$cbm_bin_dir" HASHD_BROWSER_INSTALL_RESULT="$BROWSER_INSTALL_RESULT" HASHD_TOOLS_OS="$tools_os" HASHD_TOOLS_ARCH="$tools_arch" bash "$WORK_DIR/scripts/install-tools.sh" "${tools_args[@]}"; then
        warn_external_tools "installer script failed"
    fi
}

# browser_runtime_outcome: print the installer's last line about the browser
# runtime, and return 0 or BROWSER_MISSING_EXIT. Prints nothing for a
# successful install. Otherwise the outcome is what install_browser and this run's
# BROWSER_INSTALL_RESULT say happened, never install-tools.sh's exit status: a
# failure there need not be the browser's, and a browser failure does not fail
# it. A runtime still in place after a failed upgrade is the previous one,
# kept, and named; the install still failed, so the status is
# BROWSER_MISSING_EXIT.
browser_runtime_outcome() {
    local runtime="${HASHD_TOOLS_DIR:-$HOME/.hashd/tools/bin}/playwright-cli" result="${BROWSER_INSTALL_RESULT:-}" reason
    if [ "${WITHOUT_BROWSER:-0}" = 1 ]; then
        if [ -x "$runtime" ]; then
            printf "browser runtime: existing runtime kept at %s, not upgraded (skipped at the operator's request via --without-browser)\n" "$runtime"
        else
            printf "browser runtime: not installed (skipped at the operator's request via --without-browser); browser validation disabled\n"
        fi
        return 0
    fi
    reason="${BROWSER_INSTALL_FAILURE:-}"
    if [ -n "$result" ] && [ -f "$result" ]; then
        if [ "$(browser_install_status "$result" outcome)" = succeeded ]; then
            return 0
        fi
        [ -n "$reason" ] || reason="$(browser_install_status "$result" reason)"
        [ -n "$reason" ] || reason="the browser install failed without recording a reason"
    elif [ -z "$reason" ]; then
        reason="install-tools.sh did not reach the browser step (it recorded no browser install outcome during this run)"
    fi
    if [ -x "$runtime" ]; then
        printf 'browser runtime: previous runtime kept at %s; the upgrade failed (%s)\n' "$runtime" "$reason"
    else
        printf 'browser runtime: not installed (%s); browser validation disabled\n' "$reason"
    fi
    return "$BROWSER_MISSING_EXIT"
}

# core_wheel_name <version>: the file name of release <version>'s core wheel
# for this platform. The core wheel is a pure-Python carrier for per-platform
# Go binaries: python tag py3-none, platform tag set explicitly by the release
# build (HASHD_WHEEL_PLAT). macOS ships an arm64 wheel (Apple Silicon; the Go
# binaries are single-arch). Names are constructed from the version + platform
# so downloads use direct CDN URLs (no GitHub API).
core_wheel_name() {
    local ABI_TAG="py3-none" wheel_platform="${PLATFORM}_${MACHINE}"
    [ "$PLATFORM" != "macosx" ] || wheel_platform="macosx_11_0_arm64"
    printf 'hashd-%s-%s-%s.whl\n' "$1" "$ABI_TAG" "$wheel_platform"
}

# download_release_asset <tag> <asset> <source> <cause>: download <asset> of
# release <tag> into $WORK_DIR from its direct release-asset CDN URL -- no
# api.github.com, so immune to the unauthenticated 60/hr limit that fresh boxes
# (no `gh` yet) used to hit -- unless this run already downloaded it:
# plan_upgrade fetches a release's core wheel before install_release fetches the
# rest. A failed download stops the install with the Diagnostic <source>, whose
# explanation ends with <cause>, so a run never holds a partial asset.
#
# An interactive terminal gets a per-wheel progress bar -- the hashd wheel is
# ~170MB and otherwise downloads in total silence (looks hung). A non-TTY run
# (CI / piped logs) stays quiet but still surfaces curl's error (-sS). --retry
# absorbs a transient CDN blip on any single wheel; without it one failed fetch
# aborts the whole install. No --max-time: the hashd wheel is large and must not
# be cut off mid-download.
download_release_asset() {
    local tag="$1" asset="$2" progress=(-sS)
    [ ! -f "$WORK_DIR/$asset" ] || return 0
    [ ! -t 2 ] || progress=(--progress-bar)
    printf '  %s\n' "$asset"
    if ! curl -fL --connect-timeout 20 --retry 3 --retry-delay 2 \
            "${progress[@]}" -o "$WORK_DIR/$asset" "https://github.com/$REPO/releases/download/$tag/$asset"; then
        die "Could not download $asset" \
            "$3" \
            "Failed to download $asset from the $tag release.\nThis is a direct CDN download (no GitHub API), so it usually means no network access$4." \
            "Check the release assets: https://github.com/$REPO/releases/tag/$tag" \
            "Then re-run: $INSTALL_RERUN"
    fi
}

# The same inventory verifies the planning probe and every payload actually
# installed. Never execute a downloaded wheel before checking its digest.
release_inventory() {
    if [ "${INVENTORY_TAG:-}" != "$1" ]; then
        rm -f "$WORK_DIR/SHA256SUMS.txt"
        download_release_asset "$1" SHA256SUMS.txt install.wheel_download ""
        INVENTORY_TAG="$1"
    fi
}

verify_release_assets() {
    local tag="$1" cause
    shift
    release_inventory "$tag"
    if ! cause="$("$UV_BIN" run --no-project --python 3.11 python - "$WORK_DIR" "$@" <<'PY' 2>&1
import hashlib
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
pins = {}
for line in (root / 'SHA256SUMS.txt').read_text().splitlines():
    match = re.fullmatch(r'([a-fA-F0-9]{64})\s+([^/\s]+)', line)
    if not match or match[2] in pins:
        sys.exit('The release inventory is malformed or contains duplicate assets.')
    pins[match[2]] = match[1].lower()
for name in sys.argv[2:]:
    with (root / name).open('rb') as asset:
        actual = hashlib.file_digest(asset, 'sha256').hexdigest()
    if pins.get(name) != actual:
        sys.exit(f'{name}: SHA-256 does not match the published release inventory.')
PY
    )"; then
        die "Verify the release bundle before installing it" install.release_integrity \
            "$cause\nNothing was replaced." \
            "Check the assets at https://github.com/$REPO/releases/tag/$tag, then re-run: $INSTALL_RERUN"
    fi
}

# Remote installs must prove their companions without repairing the live copy.
# This checks wheel payloads, unlike the CLI's independent check of the receipt,
# effective launcher, PATH and companions after replacement.
prepare_remote_release() {
    REMOTE_TOOLS_PREPARED=0
    REMOTE_BROWSER_PREPARE_DIR=
    if ! remote_server_paired && [ -z "${HASHD_CLIENT_MATCH_GATE:-}" ]; then
        return 0
    fi
    local cause base_url="https://raw.githubusercontent.com/$REPO/$RELEASE_TAG"
    # Fetch failures can record a browser outcome; keep even that evidence
    # private until preparation and the mutation gate have succeeded.
    HASHD_TOOLS_DIR="$WORK_DIR/remote-tools" fetch_install_tools "$base_url"
    mkdir -p "$WORK_DIR/vendor"
    curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
        "$base_url/vendor/cbm.lock" -o "$WORK_DIR/vendor/cbm.lock" ||
        die "Read the release's companion pins" install.release_integrity \
            "vendor/cbm.lock could not be downloaded. Nothing was replaced." "Restore access to the release, then re-run: $INSTALL_RERUN"
    if ! cause="$("$UV_BIN" run --no-project --python 3.11 python - "$WHEEL" "$VERSION" "$WORK_DIR" "$PLATFORM" "$MACHINE" <<'PY' 2>&1
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import zipfile

wheel, version, work, system, arch = sys.argv[1:]
root = Path(work)
stage = root / 'remote-bin'
stage.mkdir()
lock = json.loads((root / 'vendor/cbm.lock').read_text())
platform = ('darwin' if system == 'macosx' else system) + '-' + {'x86_64': 'amd64', 'aarch64': 'arm64'}.get(arch, arch)
pin = lock['platforms'][platform].get('binary_sha256', '')
with zipfile.ZipFile(wheel) as bundle:
    for name, pattern, wanted in (
        ('hashd', r'hashd version (\S+)', version),
        ('hashd-web', r'hashd-web (\S+) \(go, [^)]+\)', version),
        ('codebase-memory-mcp', r'codebase-memory-mcp (\S+)', lock['version']),
    ):
        target = stage / name
        content = bundle.read(f'hashd-{version}.data/data/bin/{name}')
        # The macOS wheel is re-signed after the packaging checksum check;
        # its published wheel digest and the version remain verifiable here.
        if name == 'codebase-memory-mcp' and system != 'macosx' and pin and hashlib.sha256(content).hexdigest() != pin:
            sys.exit(f'{name}: binary SHA-256 does not match vendor/cbm.lock.')
        target.write_bytes(content)
        target.chmod(0o755)
        output = subprocess.check_output([str(target), '--version'], text=True).splitlines()[0]
        match = re.fullmatch(pattern, output)
        if not match or match[1].removeprefix('v') != wanted.removeprefix('v'):
            sys.exit(f'{name}: expected {wanted}, observed {output!r}.')
    name = 'codebase-memory-mcp.sha256'
    member = f'hashd-{version}.data/data/bin/{name}'
    if system == 'macosx' and member in bundle.namelist():
        (stage / name).write_bytes(bundle.read(member))
(stage / 'python3').symlink_to(sys.executable)
PY
    )"; then
        die "Verify the staged release companions" install.release_integrity \
            "$cause\nNothing was replaced." "Correct the release assets, then re-run: $INSTALL_RERUN"
    fi
    # Reuse the release's installer and its archive checks, with private
    # destinations. No live tool is displaced by this preparation.
    if ! grep -q HASHD_TOOLS_REQUIRE_ALL "$WORK_DIR/scripts/install-tools.sh"; then
        die "Use a release that supports protected companion preparation" install.release_integrity \
            "This release's tool installer cannot report every preparation failure. Nothing was replaced." \
            "Ask the server operator to publish a release with protected companion preparation, then retry hashd upgrade."
    fi
    if ! PATH="$WORK_DIR/remote-bin:$PATH" HASHD_TOOLS_DIR="$WORK_DIR/remote-tools" \
        HASHD_PACKAGE_BIN_DIR="$WORK_DIR/remote-bin" HASHD_RELEASE_TAG="$RELEASE_TAG" \
        HASHD_TOOLS_OS="$PLATFORM" HASHD_TOOLS_ARCH="$MACHINE" HASHD_TOOLS_REQUIRE_ALL=1 \
        bash "$WORK_DIR/scripts/install-tools.sh" --without-browser; then
        die "Prepare the release's companion tools" install.release_integrity \
            "Companion preparation failed. Nothing was replaced." "Resolve the installer failure above, then re-run: $INSTALL_RERUN"
    fi
    local expected observed
    expected="$(sed -n 's/^DELTA_VERSION="\([0-9][0-9.]*\)".*/\1/p' "$WORK_DIR/scripts/install-tools.sh")"
    observed="$("$WORK_DIR/remote-tools/delta" --version)" || observed=""
    if [ -z "$expected" ] || [ "$observed" != "delta $expected" ]; then
        die "Verify the staged delta companion" install.release_integrity \
            "Expected delta $expected, observed $observed. Nothing was replaced." "Correct the release's tool pins or download failure, then re-run: $INSTALL_RERUN"
    fi
    REMOTE_TOOLS_PREPARED=1
    REMOTE_BROWSER_PREPARE_DIR="$WORK_DIR/remote-tools"
}

# A candidate browser lives in the authorized tools scope, but belongs to this
# attempt until its launcher is published. Reused live runtimes have no marker.
cleanup_release_preparation() {
    if [ -f "$WORK_DIR/remote-tools/.browser-prepared-runtime" ]; then
        local runtime
        IFS= read -r runtime < "$WORK_DIR/remote-tools/.browser-prepared-runtime"
        rm -rf "$runtime"
    fi
    rm -rf "$WORK_DIR"
}

# plan_upgrade <tag>: before anything is replaced, work out the releases this
# machine must install before release <tag>. Ask <tag>, through
# check_release_upgrade on its core wheel, whether it can upgrade the
# databases. While a release refuses them as older than its floor, ask the floor
# release it names, from that release's own core wheel, and so on back, until a
# release accepts the databases or predates upgrade-check. Sets UPGRADE_STEPS
# to the floor releases, oldest first: empty when <tag> can upgrade this
# machine itself, a fresh one or one paired to a remote server.
#
# A below-floor refusal is recognized by its Diagnostic's source line
# (db.migrate.below_minimum), as the restart classification in install_release
# reads its refusals, and the floor release is the tag the refusal prints alone
# on stdout, never anything read from its prose. The script compares no
# versions: each release states its own floor. Any other refusal, and a
# below-floor refusal that does not name one release this way (or names one
# already planned), is shown as the release wrote it and stops the install with
# nothing replaced, as install_release's own check does.
#
# A release that refuses is a later step of the upgrade, whose restart skips
# its backup (the upgrade takes one, at the first step). Whether it can is that
# release's answer: its `help restart`, from the hashd just extracted for its
# check, lists --skip-backup. Sets UPGRADE_NO_SKIP_BACKUP to the space-padded
# tags whose help does not; a help that did not run stops the install as the
# upgrade-check probe does.
plan_upgrade() {
    local tag="$1" wheel floor status help out="$WORK_DIR/upgrade-check.out" err="$WORK_DIR/upgrade-check.err"
    UPGRADE_STEPS=()
    UPGRADE_NO_SKIP_BACKUP=" "
    while :; do
        step "Asking hashd $tag whether it can upgrade this machine"
        wheel="$(core_wheel_name "${tag#v}")"
        download_release_asset "$tag" "$wheel" install.wheel_download \
            ", or no wheel was published for this platform ($PLATFORM/$MACHINE)"
        verify_release_assets "$tag" "$wheel"
        status=0
        check_release_upgrade "$WORK_DIR/$wheel" "${tag#v}" "$out" "$err" || status=$?
        [ "$status" -ne 0 ] || return 0
        floor="$(cat "$out")"
        if ! grep -Eq '^[[:space:]]*--> db\.migrate\.below_minimum[[:space:]]*$' "$err" ||
            ! [[ "$floor" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
            floor=""
        fi
        case " $1 ${UPGRADE_STEPS[*]} " in *" $floor "*) floor="" ;; esac
        if [ -z "$floor" ]; then
            cat "$out"
            cat "$err" >&2
            printf '\nNothing was replaced: an installed hashd, its tools and its running server are as they were.\n' >&2
            exit "$status"
        fi
        help="$("$WORK_DIR/hashd" help restart </dev/null 2>&1)" || release_probe_failed "$WORK_DIR/hashd" "$help"
        case "$help" in
            *--skip-backup*) ;;
            *) UPGRADE_NO_SKIP_BACKUP+="$tag " ;;
        esac
        UPGRADE_STEPS=("$floor" ${UPGRADE_STEPS[@]+"${UPGRADE_STEPS[@]}"})
        tag="$floor"
    done
}

# confirm_upgrade_chain <wanted tag>: before anything is replaced, show every
# release a multi-step upgrade installs (UPGRADE_STEPS, then <wanted tag>) and
# what it backs up, naming each later step that cannot skip its backup
# (UPGRADE_NO_SKIP_BACKUP), and ask once. With --without-start (WITHOUT_START=1)
# it stops without asking, even when --yes is set: each intermediate release
# must restart the server to migrate the databases before the next release
# installs. Otherwise --yes (ASSUME_YES) answers yes, or the question is asked
# on the terminal (/dev/tty: `curl | bash` keeps stdin busy). Without a
# terminal, or on any answer but yes, it stops with nothing replaced, naming
# the one command that runs the whole upgrade unattended. Sets UPGRADE_RERUN to
# that command: the installer with --yes and always --version <wanted tag>, so
# a release published meanwhile cannot change what it installs, and this run's
# --without-browser and --without-service, which apply to every step.
# --without-start is deliberately never added to UPGRADE_RERUN because the
# refusal names the run without it so each step's restart can migrate the
# databases. --yes never authorizes --replace-install.
confirm_upgrade_chain() {
    local wanted="$1" tag n=0 plan answer="" flags=""
    [ "${WITHOUT_BROWSER:-0}" != 1 ] || flags+=" --without-browser"
    [ "${WITHOUT_SERVICE:-0}" != 1 ] || flags+=" --without-service"
    # Always build UPGRADE_RERUN without --without-start (even when
    # INSTALL_RERUN carries it): each step's restart must migrate the databases.
    UPGRADE_RERUN="curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash -s -- --yes --version $wanted$flags"
    plan="This machine's databases are older than hashd $wanted upgrades. The installer upgrades them through the releases in between, installing these in order:"
    for tag in "${UPGRADE_STEPS[@]}" "$wanted"; do
        n=$((n + 1))
        plan+=$'\n'"  $n. hashd $tag"
    done
    plan+=$'\n'"One backup is taken, before the first step; the later steps skip theirs. A later step that fails is not rolled back automatically and needs manual recovery from that backup (docs/BACKUP.md)."
    for tag in $UPGRADE_NO_SKIP_BACKUP; do
        plan+=$'\n'"hashd $tag has no way to skip its backup: its step takes its own archive, as a single install of it does."
    done
    if remote_server_paired || [ -n "${HASHD_CLIENT_MATCH_GATE:-}" ]; then
        die "Upgrade the databases on their server" install.upgrade_chain \
            "$plan\nA remote client or runner cannot start a local server or migrate databases. Nothing was replaced." \
            "Ask the server operator to complete its intermediate-release procedure, then retry this remote installation."
    elif [ "${WITHOUT_START:-0}" = 1 ]; then
        plan+=$'\n'"A multi-step upgrade cannot run with --without-start: each intermediate release must restart the server to migrate the databases before the next release installs."
    elif [ "${ASSUME_YES:-0}" = 1 ]; then
        answer=yes
        step "Upgrading through the releases in between (--yes)"
        printf '%s\n' "$plan"
    elif { : </dev/tty; } 2>/dev/null; then
        printf '\n%s\nUpgrade through them now? [y/N] ' "$plan" >/dev/tty
        IFS= read -r answer </dev/tty || answer=""
    fi
    case "$answer" in
        y|Y|yes|Yes|YES) return 0 ;;
    esac
    die "Upgrade this machine through the releases in between" "install.upgrade_chain" \
        "$plan\n\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
        "To install them in order, without further questions, run: $UPGRADE_RERUN"
}

# upgrade_step_outcome <status>: after the report of a step that stopped a
# multi-step upgrade, say where the upgrade stopped and the one command that
# continues it. That command checks the databases again, so it plans only the
# releases still needed. A step that stopped before its package install
# (UPGRADE_REPLACING empty) leaves the machine on the last release whose
# upgrade finished, or the one it had before. One that stopped during the
# package install, before the core wheel was installed (installing), may have
# left the installed files unchanged or partly replaced. One that stopped after
# (replaced) leaves it as the step's own report above says, as a single
# --version install of that release does; when that step skipped its backup
# (UPGRADE_SKIPS_BACKUP), recovery is manual, from the archive step 1 created
# (UPGRADE_BACKUP) if it is still on disk; otherwise it says none remains.
# Prints nothing for a single-release
# install, a successful step, or once the last step is done. Returns <status>.
upgrade_step_outcome() {
    local status="$1" finished
    [ "$status" -ne 0 ] && [ -n "${UPGRADE_STEP:-}" ] && [ "${UPGRADE_TOTAL:-1}" -gt 1 ] || return "$status"
    finished="the hashd it had before this upgrade (no step finished)"
    [ -z "${UPGRADE_ORIGINAL:-}" ] || finished="hashd $UPGRADE_ORIGINAL, the release it had before this upgrade (no step finished)"
    [ -z "${UPGRADE_FINISHED:-}" ] || finished="hashd $UPGRADE_FINISHED, the last release whose upgrade finished"
    {
        printf '\nThe upgrade stopped at step %s of %s, hashd %s; nothing more was installed.\n' "$UPGRADE_STEP" "$UPGRADE_TOTAL" "$UPGRADE_STEP_TAG"
        if [ "${UPGRADE_REPLACING:-}" = replaced ]; then
            printf 'Before this step the machine was on %s.\n' "$finished"
            printf "hashd %s's files were already installed when the step stopped: this machine is as the step's report above describes, as a single --version %s install leaves it.\n" "$UPGRADE_STEP_TAG" "$UPGRADE_STEP_TAG"
            if [ -n "${UPGRADE_SKIPS_BACKUP:-}" ]; then
                # Retention (upgrade.backup.keep) may have removed step 1's
                # archive since; name it only while it is still on disk.
                if [ -n "${UPGRADE_BACKUP:-}" ] && [ -f "$UPGRADE_BACKUP" ]; then
                    printf "This step skipped its own backup, so it was not rolled back: recovery is manual (docs/BACKUP.md), from this upgrade's one backup, %s, taken at step 1.\n" "$UPGRADE_BACKUP"
                else
                    printf 'This step skipped its own backup, so it was not rolled back: recovery is manual (docs/BACKUP.md). No pre-upgrade backup archive remains on disk under %s.\n' "$OPS_ROOT/backups"
                fi
            fi
        elif [ "${UPGRADE_REPLACING:-}" = installing ]; then
            printf 'Before this step the machine was on %s.\n' "$finished"
            printf 'The package installation of hashd %s failed: the installed hashd files may be unchanged or partly replaced.\n' "$UPGRADE_STEP_TAG"
            # The step never reached its restart, so it took no backup of its
            # own, whatever it planned: step 1's archive is the one there is,
            # named while it is still on disk.
            if [ -n "${UPGRADE_BACKUP:-}" ] && [ -f "$UPGRADE_BACKUP" ]; then
                printf "This upgrade's one backup, %s, taken at step 1, is on disk for a manual recovery (docs/BACKUP.md).\n" "$UPGRADE_BACKUP"
            elif [ -n "${UPGRADE_BACKUP:-}" ]; then
                printf "This upgrade's one backup, %s, taken at step 1, is no longer on disk: no pre-upgrade backup archive remains under %s.\n" "$UPGRADE_BACKUP" "$OPS_ROOT/backups"
            fi
        else
            printf 'The step stopped before it replaced hashd: this machine is on %s.\n' "$finished"
        fi
        printf 'Correct the reported error, then continue the upgrade: %s\n' "$UPGRADE_RERUN"
    } >&2
    return "$status"
}

# install_restart <log> <skip backup>: run install_release's restart of
# $HASHD_BIN, streamed and kept in <log>, and return its exit status. With
# <skip backup> set (a later step of a multi-step upgrade) the restart skips
# its archive with --skip-backup. A restart that refuses that flag
# (restart.skip_backup, read from its source line as install_release reads its
# other refusals) has nothing to back up and has stopped nothing yet: run the
# same restart again without the flag, which then creates no archive either.
install_restart() {
    local args=(restart --in-place-upgrade --reclaim-port) status
    [ -z "$2" ] || args+=(--skip-backup)
    HASHD_PREVIOUS_LOCATION="$PREVIOUS_LOCATION" \
    HASHD_PREVIOUS_BUILD_ID="${PREVIOUS_LOCATION:+$PREVIOUS_LOCATION/build-identity}" \
        "$HASHD_BIN" "${args[@]}" </dev/null 2>&1 | tee "$1"
    status=${PIPESTATUS[0]}
    if [ "$status" -ne 0 ] && [ -n "$2" ] &&
        grep -Eq '^[[:space:]]*--> restart\.skip_backup[[:space:]]*$' "$1"; then
        install_restart "$1" ""
        return
    fi
    return "$status"
}

# upgrade_archives: the upgrade archives under $OPS_ROOT/backups, one per line.
upgrade_archives() {
    local archive
    for archive in "$OPS_ROOT"/backups/hashd-backup-*.tar.gz; do
        [ ! -e "$archive" ] || printf '%s\n' "$archive"
    done
}

# check_without_start_upgrade: refuse --without-start when a local server's
# database is already present in $OPS_ROOT. --without-start is for fresh
# installs, image builds, and remote clients (which have no local hashd.db);
# upgrading an existing local server has to restart the server to migrate its
# databases and finish the upgrade with the pre-replacement recovery handoff.
# Deliberately not remote_server_paired: that check treats only 127.0.0.1,
# localhost and [::1] as local and would let a local server at 127.0.0.2 or a
# LAN address slip past. At preflight hashd's own restartHostsLocalServer
# answer is not available yet, so fail closed and treat any existing
# $OPS_ROOT/hashd.db as local. Stops before anything is replaced and names the
# same run without --without-start.
check_without_start_upgrade() {
    [ "${WITHOUT_START:-0}" = 1 ] || return 0
    [ -f "$OPS_ROOT/hashd.db" ] || return 0
    local rerun="curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash" flags=""
    [ "${REPLACE_INSTALL:-0}" != 1 ] || flags+=" --replace-install"
    [ "${WITHOUT_BROWSER:-0}" != 1 ] || flags+=" --without-browser"
    [ "${WITHOUT_SERVICE:-0}" != 1 ] || flags+=" --without-service"
    [ "${ASSUME_YES:-0}" != 1 ] || flags+=" --yes"
    [ -z "${REQUESTED_TAG:-}" ] || flags+=" --version $REQUESTED_TAG"
    local runner_rerun="$rerun -s --$flags --without-start"
    [ -z "$flags" ] || rerun="$rerun -s --$flags"
    die "--without-start cannot be used to upgrade an existing local hashd server" \
        "install.without_start_upgrade" \
        "A local server database already exists at $OPS_ROOT/hashd.db. --without-start is for fresh installs, image builds, and remote clients; upgrading an existing local server has to restart the server to migrate its databases and finish the upgrade.\n\nNothing was replaced: an installed hashd, its tools and its running server are as they were." \
        "Re-run the installer without --without-start: $rerun" \
        "For a remote-only runner whose unused $OPS_ROOT/hashd.db was created by an earlier install, verify that no local server uses it, then remove it before re-running with --without-start. A runner profile alone does not establish that a database is unused. After manually removing the unused database, re-run: $runner_rerun"
}

# setup.sh and installer tests source definitions without running installation.
if [ -n "${BASH_SOURCE[0]:-}" ] && [ "${BASH_SOURCE[0]}" != "$0" ]; then
    return 0
fi

set -e
REPLACE_INSTALL=0
ASSUME_YES=0
WITHOUT_BROWSER=0
WITHOUT_SERVICE=0
WITHOUT_START=0
REQUESTED_TAG=""
INSTALL_USAGE="Usage: install.sh [--replace-install] [--without-browser] [--without-service] [--without-start] [--yes] [--version <tag>]
  --without-start  Install without starting the server, so no secret or TLS keys are created (use when building a container image, for fresh installs, or for remote clients; refused when upgrading an existing local server installation)."
while [ $# -gt 0 ]; do
    case "$1" in
        --replace-install) REPLACE_INSTALL=1 ;;
        --without-browser) WITHOUT_BROWSER=1 ;;
        --without-service) WITHOUT_SERVICE=1 ;;
        --without-start) WITHOUT_START=1 ;;
        # Answers yes to running `hashd browser setup` and to upgrading through
        # the releases in between (confirm_upgrade_chain); never authorizes
        # replacement (--replace-install).
        -y|--yes) ASSUME_YES=1 ;;
        --version)
            # The tag as published (v0.12.0); a missing "v" is not added.
            case "${2:-}" in
                ''|-*) echo "$INSTALL_USAGE" >&2; exit 1 ;;
            esac
            REQUESTED_TAG="$2"
            shift
            ;;
        *) echo "$INSTALL_USAGE" >&2; exit 1 ;;
    esac
    shift
done

# The command every ordinary refusal offers to re-run: it keeps the requested
# release and browser, service and startup options, so retry advice never
# enables skipped setup or installs the latest release. Upgrade refusals omit
# --without-start because an upgrade must restart the server.
INSTALL_RERUN="curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash"
INSTALL_RERUN_ARGS=""
[ -z "$REQUESTED_TAG" ] || INSTALL_RERUN_ARGS+=" --version $REQUESTED_TAG"
[ "$WITHOUT_BROWSER" != 1 ] || INSTALL_RERUN_ARGS+=" --without-browser"
[ "$WITHOUT_SERVICE" != 1 ] || INSTALL_RERUN_ARGS+=" --without-service"
[ "$WITHOUT_START" != 1 ] || INSTALL_RERUN_ARGS+=" --without-start"
if [ -n "$INSTALL_RERUN_ARGS" ]; then
    INSTALL_RERUN="$INSTALL_RERUN -s --$INSTALL_RERUN_ARGS"
fi

# Refuse before dependency installation, downloads, migrations, or service changes.
OPS_ROOT="${HASHD_OPS_ROOT:-$(hashd_install_default_root '' "$(hashd_install_path "$HOME/.hashd")")}"
OPS_ROOT="$(hashd_install_path "$OPS_ROOT")"
# Export only after the preflight, which tells an exported root from a chosen one.
hashd_install_preflight "$OPS_ROOT" "$REPLACE_INSTALL" 'packaged hashd (uv/pipx managed)'
export HASHD_OPS_ROOT="$OPS_ROOT"
check_without_start_upgrade

# --- Detect platform ---
OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
    Linux)  PLATFORM="linux" ;;
    Darwin) PLATFORM="macosx" ;;
    *)
        echo "Unsupported OS: $OS"
        exit 1
        ;;
esac

case "$ARCH" in
    x86_64)  MACHINE="x86_64" ;;
    aarch64|arm64) MACHINE="aarch64" ;;
    *)
        echo "Unsupported architecture: $ARCH"
        exit 1
        ;;
esac

printf '%shashd installer%s  %s%s (%s)%s\n' "$C_BOLD" "$C_RESET" "$C_DIM" "$PLATFORM" "$MACHINE" "$C_RESET"

# --- Preflight: git is a hard prerequisite ---
#
# hashd shells out to the system git for every project op (worktrees, commits,
# merges). Unlike the specialty tools this installer vendors (gitleaks,
# git-delta, the forge CLIs), git is a base system dependency -- like a C
# library -- that hashd requires but never installs. hashd refuses a git older
# than 2.46. Fail here, before any download or toolchain work, with the
# commands that fix it.
GIT_TITLE=""
if ! command -v git &>/dev/null; then
    GIT_TITLE="git is required but was not found on PATH"
else
    GIT_VERSION="$(git --version 2>/dev/null | extract_semver || true)"
    IFS=. read -r GIT_MAJOR GIT_MINOR _ <<<"${GIT_VERSION:-0.0.0}"
    if [ -z "$GIT_VERSION" ]; then
        GIT_TITLE="git on PATH did not report its version; hashd requires git 2.46 or newer"
    elif [ "$GIT_MAJOR" -lt 2 ] || { [ "$GIT_MAJOR" -eq 2 ] && [ "$GIT_MINOR" -lt 46 ]; }; then
        GIT_TITLE="git $GIT_VERSION is older than 2.46, the oldest git hashd supports"
    fi
fi
if [ -n "$GIT_TITLE" ]; then
    GIT_HELP=()
    while IFS= read -r line; do GIT_HELP+=("$line"); done < <(git_install_hint)
    die "$GIT_TITLE" \
        "install.preflight" \
        "hashd drives every project through git -- creating worktrees, committing micro-commits, and merging -- by shelling out to your system git.\nIt is a base system prerequisite the installer checks for but does not provide." \
        "${GIT_HELP[@]}" \
        "Then re-run this installer${INSTALL_RERUN_ARGS:+ ($INSTALL_RERUN)}."
fi

# --- Resolve the release ---
#
# Before the toolchain step, which can download uv or pipx: a release that
# cannot be installed is refused before anything is downloaded or installed.
if [ -n "$REQUESTED_TAG" ]; then
    step "Checking release $REQUESTED_TAG"
    verify_release_tag "$REQUESTED_TAG"
    RELEASE_TAG="$REQUESTED_TAG"
    ok "Release" "$RELEASE_TAG (requested)"
else
    step "Finding latest release"

    # Resolve the latest tag WITHOUT api.github.com. github.com/<repo>/releases/latest
    # is a web/CDN 302 redirect to /releases/tag/<tag> -- no 60/hr unauthenticated
    # cap, the cap that broke fresh-box installs (no `gh` yet, so unauthenticated).
    RELEASE_URL="$(curl -fsSL -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest" 2>/dev/null || true)"
    RELEASE_TAG=""
    case "$RELEASE_URL" in
        */releases/tag/*) RELEASE_TAG="${RELEASE_URL##*/releases/tag/}" ;;
    esac

    if [ -z "$RELEASE_TAG" ]; then
        die "No hashd release found" \
            "install.release_lookup" \
            "Could not read the latest release from github.com/$REPO.\nThis usually means no network access or GitHub is unreachable." \
            "Check connectivity, then re-run: $INSTALL_RERUN" \
            "Or browse releases manually: https://github.com/$REPO/releases"
    fi

    ok "Latest release" "$RELEASE_TAG"
fi

# --- Install toolchain ---
#
# Every machine installs hashd through uv, on the Python uv provides, so
# nothing the install builds depends on the machine's own Python or pipx. A
# machine that has hashd under pipx is moved at this upgrade (move_pipx_hashd).
step "Preparing uv"
PIPX_HASHD=0
if command -v pipx &>/dev/null && pipx list --short 2>/dev/null | grep -q '^hashd '; then
    PIPX_HASHD=1
fi
bootstrap_uv

WORK_DIR=$(mktemp -d)
trap cleanup_release_preparation EXIT

# stage_release <tag>: download release <tag>'s wheels into $WORK_DIR, those
# already there excepted, and set RELEASE_TAG, VERSION, WHEEL and the other
# per-release globals to it.
stage_release() {
    RELEASE_TAG="$1"
    # --- Resolve wheel names (downloaded via direct release-asset CDN URLs) ---
    VERSION="${RELEASE_TAG#v}"
    WHEEL="$(core_wheel_name "$VERSION")"
    BOT_WHEEL="hashd_bot_telegram-${VERSION}-py3-none-any.whl"
    TUI_WHEEL="hashd_tui-${VERSION}-py3-none-any.whl"
    CLIENT_WHEEL="hashd_client-${VERSION}-py3-none-any.whl"
    step "Downloading wheels"
    # The inventory has the same filename at every step of a multi-release upgrade.
    release_inventory "$RELEASE_TAG"
    release_extras || die "Invalid release inventory for $RELEASE_TAG" install.wheel_download \
        "SHA256SUMS.txt is incomplete or malformed." "Check the release assets: https://github.com/$REPO/releases/tag/$RELEASE_TAG"
    for _wheel in "$WHEEL" "$CLIENT_WHEEL" "$BOT_WHEEL" "${CONNECTORS[@]}" "$TUI_WHEEL" ${CONSTRAINTS:+"$CONSTRAINTS"}; do
        _download_source="install.wheel_download"
        _download_cause=", or no wheel was published for this platform ($PLATFORM/$MACHINE)"
        case "$_wheel" in
            "$CONSTRAINTS")
                _download_source="install.constraints_download"
                _download_cause=""
                ;;
        esac
        download_release_asset "$RELEASE_TAG" "$_wheel" "$_download_source" "$_download_cause"
    done
    verify_release_assets "$RELEASE_TAG" "$WHEEL" "$CLIENT_WHEEL" "$BOT_WHEEL" "${CONNECTORS[@]}" "$TUI_WHEEL" ${CONSTRAINTS:+"$CONSTRAINTS"}

    # Resolve to absolute paths for the install step (the loop verified each download).
    WHEEL="$WORK_DIR/$WHEEL"
    BOT_WHEEL="$WORK_DIR/$BOT_WHEEL"
    TUI_WHEEL="$WORK_DIR/$TUI_WHEEL"
    CLIENT_WHEEL="$WORK_DIR/$CLIENT_WHEEL"
    CONSTRAINTS="${CONSTRAINTS:+$WORK_DIR/$CONSTRAINTS}"

    ok "Downloaded wheels" "CLI + server + client SDK + bot + connectors + TUI"
}

# install_release <tag>: install one release over this machine, from its
# wheels through the restart that migrates and starts it: derive the wheel
# names, download them into $WORK_DIR, ask the release whether it can upgrade
# this machine, install the browser runtime, preserve the previous build,
# replace the wheels, install the external tools from <tag>, configure the
# owner and the service, and restart. Sets RELEASE_TAG, VERSION, WHEEL and the
# other per-release globals the helpers above read. A refusal or failure exits
# the installer, as each step always has. The once-per-run steps (the doctor
# report, the forge notes, the shell-reload advice and the browser outcome)
# stay after the call.
install_release() {
    RELEASE_TAG="$1"
    # Non-empty for a later step of a multi-step upgrade, whose restart skips
    # its backup: the upgrade's one backup is the first step's archive.
    local skip_backup="${2:-}"
    # How far this release got in replacing the installed hashd, for
    # upgrade_step_outcome's report: "", installing, replaced.
    UPGRADE_REPLACING=""
    # Each release installs with its own install-tools.sh and vendor locks, not
    # those an earlier step of a multi-step upgrade fetched into $WORK_DIR.
    rm -rf "$WORK_DIR/scripts" "$WORK_DIR/vendor"
    stage_release "$RELEASE_TAG"

    # Forge CLIs (gh, glab, bkt, tea) are installed further down by
    # scripts/install-tools.sh, which owns every vendored tool and its pin.
    # Nothing between here and there needs one.

    # --- Ask the release whether it can upgrade this machine ---
    upgrade_check_status=0
    check_release_upgrade "$WHEEL" "$VERSION" || upgrade_check_status=$?
    if [ "$upgrade_check_status" -ne 0 ]; then
        printf '\nNothing was replaced: an installed hashd, its tools and its running server are as they were.\n' >&2
        exit "$upgrade_check_status"
    fi
    check_without_start_upgrade
    prepare_remote_release

    # --- Install the browser runtime ---
    # Against the staged release, before the wheels and the other tools replace
    # the installed ones, so that a stop here leaves an installed hashd, its tools
    # and its running server as they were. Use the selected release's installer
    # and npm lock, not moving main. Browser binaries remain install-time upstream
    # downloads, never wheel payloads.
    TOOLS_BASE_URL="https://raw.githubusercontent.com/$REPO/$RELEASE_TAG"
    TOOLS_OS="$PLATFORM"
    if [ "$TOOLS_OS" = "macosx" ]; then
        TOOLS_OS="darwin"
    fi
    TOOLS_ARCH="$MACHINE"
    case "$TOOLS_ARCH" in
        x86_64) TOOLS_ARCH="amd64" ;;
        aarch64) TOOLS_ARCH="arm64" ;;
    esac
    install_browser "$TOOLS_BASE_URL" "$TOOLS_OS" "$TOOLS_ARCH"

    # --- Install hashd wheels ---
    # Snapshot the actual prior installation before either wheel replacement or
    # external-tool refresh. Only restart receives this handoff; normal startup
    # continues to resolve the replacement installation. A --skip-backup
    # restart (skip_backup) never selects a recovery build, so it preserves none.
    previous_launcher="$(hashd_launcher)"
    PREVIOUS_LOCATION="$([ -n "$skip_backup" ] || hashd_install_preserve "$previous_launcher")"
    # The last step before anything is replaced: a client match's
    # authorization is read again here, after every preparation.
    check_without_start_upgrade
    hashd_install_preflight "$OPS_ROOT" "$REPLACE_INSTALL" "$HASHD_BIN" || return
    client_match_gate
    trap hashd_install_packaged_outcome EXIT
    # install_via_* sets it to "replaced" once the core wheel is installed.
    UPGRADE_REPLACING=installing
    # Either pipx (healthy existing toolchain) or uv (provides Python 3.11+ and the
    # install mechanism on a bare box). Both land entry points in ~/.local/bin.
    install_via_uv
    [ "$PIPX_HASHD" != 1 ] || move_pipx_hashd

    mkdir -p "$OPS_ROOT"/{projects,workstreams,worktrees,runs,locks,cache,secrets,config}
    if [ ! -x "$HASHD_BIN" ]; then
        # uv tool install puts entry points directly in ~/.local/bin; pipx puts
        # them there via the promote step above. Resolve whatever is on PATH.
        if command -v hashd &>/dev/null; then
            HASHD_BIN="$(command -v hashd)"
        fi
    fi
    if [ ! -x "$HASHD_BIN" ]; then
        die "Installed hashd not found on PATH" \
            "install.hashd_missing" \
            "hashd installed but the hashd entry point is not at $HASHD_BIN and not on PATH.\nInstall method: uv." \
            "Open a new shell or run: export PATH=\"\$HOME/.local/bin:\$PATH\"" \
            "Then re-run: $INSTALL_RERUN"
    fi
    bin_dir="$(dirname "$HASHD_BIN")"
    hashd_install_record "$HASHD_BIN" "$OPS_ROOT"
    ln -sf hashd "$bin_dir/wf"
    ln -sf hashd "$bin_dir/ha"

    # uv/pipx wire the entry-points dir onto PATH for bash, but not reliably for
    # zsh -- so hashd/wf land in ~/.local/bin yet read as command-not-found in a
    # fresh macOS (zsh) terminal. Persist it into the zsh rc too.
    ensure_dir_on_path "$bin_dir" "# hashd bin dir (managed by hashd install scripts)"

    install_completions

    # --- Install external tools (gitleaks, git-delta, ...) ---
    # Use the selected release's installer, not moving main. The browser runtime
    # was installed before the wheels.
    step "Installing external tools (gitleaks, git-delta, ripgrep, forge CLIs)"
    # Wire the bundled-tools dir onto PATH before the install runs, so the freshly
    # dropped gitleaks/delta binaries resolve as bare commands everywhere (the
    # user's shell and any subprocess), not just via hashd's tools-dir-aware code.
    ensure_tools_dir_on_path
    install_external_tools "$TOOLS_BASE_URL" "$TOOLS_OS" "$TOOLS_ARCH"
    # The core receipt is written before companions. Recovery may accept this
    # release only after every prepared companion has been published.
    printf '%s\n' "$RELEASE_TAG" > "$(dirname "$(hashd_install_path "$HASHD_BIN")")/.hashd-companions"

    # Existing databases stay untouched until restart has passed its read-only
    # prechecks and stopped the old server. Fresh owner bootstrap creates its DB.

    # hashd-server fails closed when no user is configured, so the first user -- the
    # active, keyless owner (the solo default identity) -- is created before the
    # server starts. This installer is non-interactive (curl | bash), so the owner is
    # derived from git config, falling back to $USER@host. Only a fresh install
    # runs it, before restart starts the new listener: pinned to
    # OWNER_BOOTSTRAP_SERVER, `admin user add` writes the owner directly and
    # never sends the add to a server, a previous installation's included.
    #
    # Without startup, leave server state for the first local start. A paired
    # client or runner has no local server to own and needs no local database.
    if [ "${WITHOUT_START:-0}" != 1 ] && ! remote_server_paired; then
        step "Configuring owner identity"
        if [ -n "${HASHD_CLIENT_MATCH_GATE:-}" ]; then
            # A client match replaces a client installation, whose server may be
            # on loopback but is never this installation's: it provisions none.
            ok "Matched a client to its server (${HASHD_SERVER_URL:-}) -- no local owner needed"
        elif [ -f "$OPS_ROOT/hashd.db" ]; then
            EXISTING_SERVER_DB=1
            ok "Existing server database -- restart checks and migrates it after stopping the old server"
        else
            OWNER_NAME="$(git config --global user.name 2>/dev/null || true)"
            OWNER_EMAIL="$(git config --global user.email 2>/dev/null || true)"
            [ -n "$OWNER_EMAIL" ] || OWNER_EMAIL="${USER:-hashd}@$(hostname -s 2>/dev/null || echo localhost)"
            [ -n "$OWNER_NAME" ] || OWNER_NAME="${USER:-hashd}"
            provision_local_owner "$HASHD_BIN" "$OWNER_EMAIL" "$OWNER_NAME" || OWNER_ADD_FAILED=1
            if [ -n "${OWNER_ADD_FAILED:-}" ]; then
                # Hard-fail: hashd-server fails closed without an owner, so a swallowed
                # failure here just surfaces later as a dead server. Better to abort the
                # install loudly with the exact recovery command.
                die "could not provision the hashd owner" \
                    "install.owner" \
                    "hashd-server fails closed until an active owner exists, so the install is not usable without one.\n${OWNER_OUTPUT}" \
                    "Create it manually, then re-run the installer: HASHD_OPS_ROOT=$OPS_ROOT $HASHD_BIN admin user add $OWNER_EMAIL --server $OWNER_BOOTSTRAP_SERVER" \
                    ${INSTALL_RERUN_ARGS:+"Then re-run: $INSTALL_RERUN"}
            fi
            ok "Owner: $OWNER_EMAIL"
        fi
    fi

    step "Starting hashd services"
    # `hashd restart` brings up Prefect + worker and registers the INSTALL-OWNED
    # infrastructure, including the housekeeping cron, on this first pass -- it
    # waits for Prefect's deployment API to accept writes before reporting success,
    # so a fresh install no longer needs a warm second restart to land housekeeping.
    # On convergence failure we retry once with output, and `set -e`
    # makes a second failure abort the install with the restart diagnostic. A failed
    # restart means the install-owned infrastructure did not converge -- that is a
    # genuinely broken install, so we stop here rather than print a misleading
    # success.
    #
    # Two explicit controls, and deliberately neither --yes nor --force:
    #   --in-place-upgrade  says this restart stands in for the installer's steps.
    #                       A packaged install never trips the manual-upgrade gate,
    #                       but this flag is also what tells a refusal that it
    #                       leaves an INCOMPLETE UPGRADE -- by this line the new
    #                       binaries are in place -- so the
    #                       refusal names the command that finishes it.
    #   --reclaim-port      authorizes killing an unrecognized process that still
    #                       holds the hashd-server port as the server starts. The
    #                       installer runs headless, where the start path refuses
    #                       rather than kills without it.
    # Without --force the restart puts a restart hold in force and WAITS, with no
    # limit of its own, until running work reaches a stopping point: an unattended
    # install interrupts nothing. The wait prints progress the whole time, so the
    # output is streamed rather than captured -- a captured wait would look like a
    # frozen install for as long as a merge or an agent stage takes.
    #
    # Pending upgrade work is backed up online under the same lifecycle lock and
    # restart hold. Start and completed-archive reports precede shutdown; snapshot
    # verification, compression and durable publication finish before services stop.
    # The archive restores databases/checkpoint/markers only: keep this installation's
    # keys, configuration, project files and retained previous build for recovery.
    #
    # The first attempt's output is also kept so terminal failures can be
    # distinguished from convergence failures, which are worth a retry:
    #   - a migration failure (restart.migration_failed): stop this invocation.
    #     Repeating a migration immediately can undo recovery; its classification
    #     does not depend on whether any services are available.
    #   - startup or workflow release remains unresolved
    #     (restart.release_unconfirmed): preserve the retained build and stop.
    #   - a refusal: the restart hold could not be put in force
    #     (restart.hold_unavailable), --force was asked for without a terminal
    #     (restart.force_headless), or this upgrade replaces the Temporal store
    #     and open work it would lose must finish first
    #     (upgrade.M024_temporal_store_wipe), or the databases are older than this
    #     release upgrades (db.migrate.below_minimum; check_release_upgrade stops a
    #     release that has upgrade-check before this point, so only one published
    #     before it reaches here). Not a convergence failure; re-running
    #     the identical command refuses again until that work is done. Print nothing more (the refusal is
    #     already on screen and names the command that finishes this install) and
    #     stop. Detected on the Diagnostic's source tag rather than its prose.
    #   - anything else. Retry once with output, exactly as before.
    #
    # A long wait is neither: the command has not exited, so there is nothing to
    # retry. Both attempts read stdin from /dev/null so the restart is headless on
    # either invocation style.
    #
    # The server is registered as its user service first, so this restart runs it
    # under the service; a refusal stops the install here, before the restart.
    # A runner profile alone is not a CLI connection. Preserve independent
    # client routing, but never register or start a default local server for it.
    RUNNER_ONLY=""
    if [ -f "$OPS_ROOT/runner-profile.json" ] && [ ! -f "$OPS_ROOT/hashd.db" ]; then
        SERVER_CONNECTION="$("$HASHD_BIN" server </dev/null)"
        if printf '%s\n' "$SERVER_CONNECTION" | grep -qx 'Source: default'; then
            RUNNER_ONLY=1
        fi
    fi
    if [ -z "$RUNNER_ONLY" ]; then
        hashd_install_service "$HASHD_BIN"
    fi
    #
    # A later step of a multi-step upgrade (skip_backup) restarts with
    # --skip-backup, and again without it when the release refuses the flag
    # (install_restart). Its retry does the same: a first attempt that migrated
    # before it failed leaves nothing to back up.
    if [ "${WITHOUT_START:-0}" != 1 ] && [ -n "$RUNNER_ONLY" ]; then
        ok "hashd installed"
        note "Paired runner; no local server started"
    elif [ "${WITHOUT_START:-0}" != 1 ]; then
        restart_log="$(mktemp)"
        set +e
        install_restart "$restart_log" "$skip_backup"
        restart_status=$?
        set -e
        if [ "$restart_status" -ne 0 ]; then
            if grep -Eq '^[[:space:]]*--> restart\.(migration_failed|release_unconfirmed)[[:space:]]*$' "$restart_log" ||
                grep -q 'restart\.hold_unavailable\|restart\.force_headless\|upgrade\.M024_temporal_store_wipe\|db\.migrate\.below_minimum' "$restart_log"; then
                rm -f "$restart_log"
                exit 1
            fi
            printf '%s   first restart did not converge; retrying with output...%s\n' "$C_DIM" "$C_RESET"
            if [ -n "$skip_backup" ]; then
                install_restart "$restart_log" "$skip_backup" || { restart_status=$?; rm -f "$restart_log"; exit "$restart_status"; }
            else
                rm -f "$restart_log"
                HASHD_PREVIOUS_LOCATION="$PREVIOUS_LOCATION" \
                HASHD_PREVIOUS_BUILD_ID="${PREVIOUS_LOCATION:+$PREVIOUS_LOCATION/build-identity}" \
                    "$HASHD_BIN" restart --in-place-upgrade --reclaim-port </dev/null
            fi
        fi
        rm -f "$restart_log"
        ok "hashd installed"
        ok "Services started"
    else
        ok "hashd installed"
        note "Server not started (--without-start); the first 'hashd start' ('hashd start --foreground' in a container) completes the setup"
    fi

    printf '\n%s+ Installed hashd %s%s\n\n' "${C_GREEN}${C_BOLD}" "$RELEASE_TAG" "$C_RESET"
}

# --- Plan the releases to install ---
# A machine whose databases the release asked for cannot upgrade (they are
# older than its floor) upgrades through the releases in between, after one
# question; any other machine installs that release alone, as before.
WANTED_TAG="$RELEASE_TAG"
plan_upgrade "$WANTED_TAG"
UPGRADE_TOTAL=$((${#UPGRADE_STEPS[@]} + 1))
if [ "$UPGRADE_TOTAL" -gt 1 ]; then
    confirm_upgrade_chain "$WANTED_TAG"
    # The installed release, before step 1 replaces it, for
    # upgrade_step_outcome; empty when its version cannot be read. The
    # installed hashd is the first launcher present, as hashd_install_preserve
    # finds it: it need not be the one the selected install method writes.
    UPGRADE_ORIGINAL=""
    while IFS= read -r _launcher; do
        if [ -e "$_launcher" ] || [ -L "$_launcher" ]; then
            UPGRADE_ORIGINAL="$("$_launcher" --version </dev/null 2>/dev/null)" || UPGRADE_ORIGINAL=""
            break
        fi
    done < <(hashd_install_launchers "$(hashd_launcher)")
    [[ "$UPGRADE_ORIGINAL" =~ ^[^[:space:]]+\ version\ ([A-Za-z0-9][A-Za-z0-9._+-]*)$ ]] &&
        UPGRADE_ORIGINAL="${BASH_REMATCH[1]}" || UPGRADE_ORIGINAL=""
    # A step that stops before it replaces anything reports where the upgrade
    # stopped too (upgrade_step_outcome).
    trap hashd_install_packaged_outcome EXIT
fi

# --- Check the operator's connector packages ---
# Against every release to install, before the first one replaces anything.
load_connector_packages
if [ "${#CONNECTOR_PACKAGES[@]}" -gt 0 ]; then
    for _tag in ${UPGRADE_STEPS[@]+"${UPGRADE_STEPS[@]}"} "$WANTED_TAG"; do
        stage_release "$_tag"
        try_connector_packages "hashd $_tag" trial_uv_tool_install
    done
fi

# --- Install each release in order ---
# Each step is installed exactly as `install.sh --version <tag>` installs it,
# with this run's flags. A step that fails stops the run (install_release
# exits), and the EXIT trap's upgrade_step_outcome says where.
#
# The upgrade takes one backup: the first step's restart archive, which the
# failure report of a later step names (UPGRADE_BACKUP: the archive that
# appeared under $OPS_ROOT/backups during that step). Every later step whose
# release can skip its own skips it (UPGRADE_SKIPS_BACKUP).
UPGRADE_STEP=0
UPGRADE_FINISHED=""
UPGRADE_BACKUP=""
UPGRADE_ARCHIVES_BEFORE=$'\n'"$(upgrade_archives)"$'\n'
for UPGRADE_STEP_TAG in "${UPGRADE_STEPS[@]}" "$WANTED_TAG"; do
    UPGRADE_STEP=$((UPGRADE_STEP + 1))
    UPGRADE_SKIPS_BACKUP=""
    if [ "$UPGRADE_STEP" -gt 1 ]; then
        case "$UPGRADE_NO_SKIP_BACKUP" in
            *" $UPGRADE_STEP_TAG "*) ;;
            *) UPGRADE_SKIPS_BACKUP=1 ;;
        esac
    fi
    [ "$UPGRADE_TOTAL" -eq 1 ] || step "Upgrade step $UPGRADE_STEP of $UPGRADE_TOTAL: hashd $UPGRADE_STEP_TAG"
    install_release "$UPGRADE_STEP_TAG" "$UPGRADE_SKIPS_BACKUP"
    [ "$UPGRADE_STEP" -lt "$UPGRADE_TOTAL" ] || break
    if [ "$UPGRADE_STEP" -eq 1 ]; then
        while IFS= read -r archive; do
            case "$UPGRADE_ARCHIVES_BEFORE" in
                *$'\n'"$archive"$'\n'*) ;;
                *) UPGRADE_BACKUP="$archive" ;;
            esac
        done < <(upgrade_archives)
    fi
    # A restart that relocated the operations root (M029) recorded the new one
    # in the receipt beside hashd; the next step upgrades it there.
    # UPGRADE_BACKUP keeps its absolute path in the root step 1 backed up.
    OPS_ROOT="$(hashd_install_receipt_root "$HASHD_BIN")"
    export HASHD_OPS_ROOT="$OPS_ROOT"
    # This step's restart finished: release its retained previous build as a
    # successful single install does on exit. A next step whose restart keeps
    # its backup preserves the build this one installed.
    hashd_install_preserved_outcome 0
    PREVIOUS_LOCATION=""
    UPGRADE_FINISHED="$UPGRADE_STEP_TAG"
done
# Past the last step, a failure is no step's (upgrade_step_outcome).
UPGRADE_STEP=""

# --- Verify with the doctor report ---
# `hashd doctor` now reads honestly: the INSTALL-OWNED checks (server, Prefect,
# housekeeping cron, bundled gitleaks + delta) must be green after a successful
# install, and the USER-SETUP gaps (git, an agent CLI, forge auth) render as a
# "Finish setup:" checklist rather than a red failure wall. doctor exits
# non-zero while setup is unfinished, so we ignore its exit here: a fresh box
# WILL have those user-setup steps outstanding, and that is expected, not a
# broken install (a broken install already aborted at the restart step above).
# The checklist is also the agent on-ramp: while a stage agent is missing or
# not signed in for hashd, it names that agent's install and sign-in commands.
# Skipped under --without-start (WITHOUT_START=1): with no server running,
# doctor would only report a stopped server.
if [ "${WITHOUT_START:-0}" != 1 ]; then
    step "Running hashd doctor"
    echo ""
    "$HASHD_BIN" doctor || true
    echo ""
fi

# --- Forge auth ---
# A machine pointed at a team server (HASHD_SERVER_URL) keeps that address as
# its client connection, as `hashd server set` does, so its next command goes
# there. hashd decides whether the address is another machine: a server box
# that names its own address saves nothing and prints nothing.
# A release from before the command (--version of an older release) has no
# such command: it saves and prints nothing, as before.
SAVED_SERVER=""
if [ -n "${HASHD_SERVER_URL:-}" ] && "$HASHD_BIN" help internal save-remote-server </dev/null 2>/dev/null | grep -q 'internal save-remote-server'; then
    SAVED_SERVER="$("$HASHD_BIN" internal save-remote-server </dev/null)" || SAVED_SERVER=""
fi
if [ -n "$SAVED_SERVER" ]; then
    ok "Client connection saved: $SAVED_SERVER"
    printf '%sSign in to that server:%s\n' "$C_BOLD" "$C_RESET"
    note "hashd login <email>"
    note "hashd login --sso"
    echo ""
fi

# A fresh install only: an upgrade of a machine that already has a server
# database keeps the forge sign-in it had.
if [ "${EXISTING_SERVER_DB:-0}" != 1 ]; then
    printf '%sAuthenticate a forge%s (only the one you use):\n' "$C_BOLD" "$C_RESET"
    note "hashd forge login --host <host>"
    note "Per-forge steps: docs/INSTALL.md, or the instructions hashd prints when a credential is missing."
    echo ""
fi

# The install always writes PATH + completions into your shell rc, so the
# current shell needs a reload before hashd, its completions, and PATH are live.
# We can't source your interactive shell from here (a child process can't mutate
# its parent's environment), so tell you exactly what to run.
case "${SHELL:-}" in
    *zsh*) RELOAD_RC="$HOME/.zshrc" ;;
    *bash*) RELOAD_RC="$HOME/.bashrc" ;;
    *) [ "${PLATFORM:-}" = "macosx" ] && RELOAD_RC="$HOME/.zshrc" || RELOAD_RC="" ;;
esac
if [ -n "$RELOAD_RC" ]; then
    printf '%sReload your shell to finish:%s source %s   (or open a new terminal)\n' "$C_BOLD" "$C_RESET" "$RELOAD_RC"
    printf '%sDriving this box over SSH or from a script?%s A non-interactive shell reads none of\n' "$C_BOLD" "$C_RESET"
    printf '  those files, so use a login shell or the full path:\n'
    printf '    ssh HOST bash -lc %shashd status%s      # login shell, picks up PATH\n' "'" "'"
    printf '    ssh HOST %s status                   # or just call it directly\n' "$HASHD_BIN"
else
    printf '%sReload your shell to finish:%s open a new terminal so PATH + completions take effect\n' "$C_BOLD" "$C_RESET"
fi
echo ""

# --- One inviting next action ---
# Not when the browser install failed: the install is not ready to work, and
# the browser line ends the output with the dedicated exit status.
BROWSER_STATUS=0
BROWSER_LINE="$(browser_runtime_outcome)" || BROWSER_STATUS=$?
if [ "$BROWSER_STATUS" -eq 0 ]; then
    printf '%sReady to work?%s Run hashd for your next step, or hashd watch for the TUI.\n' "$C_BOLD" "$C_RESET"
    printf '  Add a project: hashd project add /path/to/your/repo\n'
    printf '  Joining a team? https://github.com/coderica-labs/hashd-code/blob/main/docs/REMOTE.md\n'
    echo ""
fi
[ -z "$BROWSER_LINE" ] || printf '%s\n' "$BROWSER_LINE"
exit "$BROWSER_STATUS"
