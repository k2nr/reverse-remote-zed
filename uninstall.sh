#!/usr/bin/env bash

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./uninstall.sh [--command NAME] SSH_HOST

Remove one reverse-remote-zed installation profile.
EOF
}

fail() {
    printf 'reverse-remote-zed uninstaller: %s\n' "$*" >&2
    exit 1
}

action() {
    printf '\n==> %s\n' "$1"
}

detail() {
    printf '    %s\n' "$1"
}

command_name=zed
ssh_host=
while (($#)); do
    case "$1" in
        --command)
            (($# >= 2)) || fail "--command requires a value"
            command_name=$2
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        -*) fail "unknown option: $1" ;;
        *)
            [[ -z "$ssh_host" ]] || fail "only one SSH host may be specified"
            ssh_host=$1
            shift
            ;;
    esac
done

[[ -n "$ssh_host" ]] || { usage >&2; exit 64; }
case "$ssh_host:$command_name" in
    *[!A-Za-z0-9._:-]*) fail "host or command name contains unsupported characters" ;;
esac

marker="reverse-remote-zed:$ssh_host"
identity_name="id_ed25519_reverse_remote_zed_$ssh_host"
known_hosts_name="known_hosts_reverse_remote_zed_$ssh_host"
auth_file="$HOME/.ssh/authorized_keys"
action "Removing the local callback authorization"
if [[ -f "$auth_file" ]]; then
    tmp=$(mktemp "$HOME/.ssh/.authorized_keys.XXXXXX")
    trap 'rm -f "${tmp:-}" "${managed_tmp:-}" "${config_tmp:-}"' EXIT
    awk -v marker="$marker" '$NF != marker' "$auth_file" > "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$auth_file"
    tmp=
    detail "Updated: local:$auth_file"
else
    detail "Not present: local:$auth_file"
fi

action "Removing the managed SSH forwarding configuration"
managed_config="$HOME/.ssh/config.reverse-remote-zed"
if [[ -f "$managed_config" ]]; then
    begin_marker="# BEGIN reverse-remote-zed:$ssh_host"
    end_marker="# END reverse-remote-zed:$ssh_host"
    managed_tmp=$(mktemp "$HOME/.ssh/.config.reverse-remote-zed.XXXXXX")
    awk -v begin="$begin_marker" -v end="$end_marker" '
        $0 == begin { skip = 1; next }
        $0 == end { skip = 0; next }
        !skip { print }
    ' "$managed_config" > "$managed_tmp"
    chmod 600 "$managed_tmp"
    mv "$managed_tmp" "$managed_config"
    managed_tmp=
    detail "Updated: local:$managed_config (removed host block: $ssh_host)"
else
    detail "Not present: local:$managed_config"
fi

action "Removing the local host profile and unused callback files"
rm -f "$HOME/.local/share/reverse-remote-zed/profiles/$ssh_host"
detail "Removed if present: local:$HOME/.local/share/reverse-remote-zed/profiles/$ssh_host"

if [[ ! -f "$managed_config" ]] || ! LC_ALL=C grep -q '[^[:space:]]' "$managed_config"; then
    rm -f "$managed_config"
    detail "Removed: local:$managed_config"
    config="$HOME/.ssh/config"
    if [[ -f "$config" ]]; then
        config_tmp=$(mktemp "$HOME/.ssh/.config.XXXXXX")
        awk '$0 != "Include ~/.ssh/config.reverse-remote-zed"' "$config" > "$config_tmp"
        chmod 600 "$config_tmp"
        mv "$config_tmp" "$config"
        config_tmp=
        detail "Updated: local:$config (removed managed Include)"
    fi
fi

if [[ -d "$HOME/.local/share/reverse-remote-zed/profiles" ]] &&
    [[ -z $(find "$HOME/.local/share/reverse-remote-zed/profiles" -type f -maxdepth 1 -print -quit) ]]; then
    rm -rf "$HOME/.local/share/reverse-remote-zed" "$HOME/.local/libexec/reverse-remote-zed"
    detail "Removed: local:$HOME/.local/share/reverse-remote-zed"
    detail "Removed: local:$HOME/.local/libexec/reverse-remote-zed"
fi

action "Removing the remote wrapper, configuration, and callback identity"
ssh "$ssh_host" "set -eu
    target=\"\$HOME/.local/libexec/reverse-remote-zed/zed\"
    command_path=\"\$HOME/.local/bin/$command_name\"
    current=\$(readlink \"\$command_path\" 2>/dev/null || true)
    if [ \"\$current\" = \"\$target\" ]; then rm -f \"\$command_path\"; fi
    rm -rf \"\$HOME/.local/libexec/reverse-remote-zed\" \
        \"\$HOME/.config/reverse-remote-zed\" \
        \"\$HOME/.local/state/reverse-remote-zed\"
    rm -f \"\$HOME/.ssh/$identity_name\" \
        \"\$HOME/.ssh/$identity_name.pub\" \
        \"\$HOME/.ssh/$known_hosts_name\""
detail "Remote SSH host: $ssh_host"
detail "Removed if managed: remote:~/.local/bin/$command_name"
detail "Removed if present: remote:~/.local/libexec/reverse-remote-zed"
detail "Removed if present: remote:~/.config/reverse-remote-zed"
detail "Removed if present: remote:~/.local/state/reverse-remote-zed"
detail "Removed if present: remote:~/.ssh/$identity_name"
detail "Removed if present: remote:~/.ssh/$identity_name.pub"
detail "Removed if present: remote:~/.ssh/$known_hosts_name"

printf '\nRemoved reverse-remote-zed profile %s. Existing SSH sessions are unchanged.\n' "$ssh_host"
