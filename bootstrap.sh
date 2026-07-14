#!/usr/bin/env bash

set -euo pipefail

fail() {
    printf 'reverse-remote-zed bootstrap: %s\n' "$*" >&2
    exit 1
}

action() {
    printf '\n==> %s\n' "$1"
}

detail() {
    printf '    %s\n' "$1"
}

command -v curl >/dev/null || fail "curl is required"
command -v tar >/dev/null || fail "tar is required"

readonly github_repository="k2nr/reverse-remote-zed"
readonly default_source_ref="11831a06d4f475a50baf8e15ed68e3adb4e6a61f"
readonly source_ref="${REVERSE_REMOTE_ZED_REF:-$default_source_ref}"
case "$source_ref" in
    ''|/*|*..*|*[!A-Za-z0-9._/-]*) fail "REVERSE_REMOTE_ZED_REF contains unsupported characters" ;;
esac

readonly archive_url="${REVERSE_REMOTE_ZED_ARCHIVE_URL:-https://codeload.github.com/$github_repository/tar.gz/$source_ref}"
temporary_root=${TMPDIR:-/tmp}
temporary_root=${temporary_root%/}
bootstrap_dir=$(mktemp -d "$temporary_root/reverse-remote-zed-bootstrap.XXXXXX")

cleanup() {
    exit_status=$?
    if [[ -d "$bootstrap_dir" ]]; then
        action "Cleaning up temporary installer files"
        rm -rf "$bootstrap_dir"
        detail "Removed: temporary:$bootstrap_dir"
    fi
    return "$exit_status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
archive="$bootstrap_dir/source.tar.gz"
action "Downloading one repository snapshot"
if [[ "$archive_url" == file://* ]]; then
    curl -fsSL "$archive_url" -o "$archive" || fail "failed to download $archive_url"
else
    curl -fsSL --proto '=https' --proto-redir '=https' "$archive_url" -o "$archive" ||
        fail "failed to download $archive_url"
fi
detail "Downloaded: $archive_url"
detail "Temporary file: $archive"

action "Extracting the installer snapshot"
tar -xzf "$archive" -C "$bootstrap_dir" --strip-components=1 || fail "invalid repository snapshot"
[[ -f "$bootstrap_dir/install.sh" && -f "$bootstrap_dir/payload/local-callback" &&
    -f "$bootstrap_dir/payload/remote-zed" &&
    -f "$bootstrap_dir/payload/select-transport" ]] || fail "repository snapshot is incomplete"
chmod 755 "$bootstrap_dir/install.sh" "$bootstrap_dir/payload/local-callback" \
    "$bootstrap_dir/payload/remote-zed" "$bootstrap_dir/payload/select-transport"

action "Running the installer"
detail "Temporary installer: $bootstrap_dir/install.sh"
"$bootstrap_dir/install.sh" "$@"
