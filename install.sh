#!/usr/bin/env bash

set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly CALLBACK_SOURCE="$SCRIPT_DIR/payload/local-callback"
readonly REMOTE_ZED_SOURCE="$SCRIPT_DIR/payload/remote-zed"
readonly TRANSPORT_SELECTOR="$SCRIPT_DIR/payload/select-transport"

usage() {
    cat <<'EOF'
Usage: ./install.sh [OPTIONS] SSH_HOST

Install reverse-remote-zed for an existing macOS -> remote SSH connection.

Options:
  --port PORT             Remote callback port (default: 27182)
  --command NAME          Remote command name (default: zed)
  --rotate-key            Replace this host's callback identity
  --no-verify             Skip the end-to-end doctor check
  -h, --help              Show this help
EOF
}

fail() {
    printf 'reverse-remote-zed installer: %s\n' "$*" >&2
    exit 1
}

action() {
    printf '\n==> %s\n' "$1"
}

detail() {
    printf '    %s\n' "$1"
}

remote_login_is_listening() {
    /usr/bin/nc -z 127.0.0.1 22 >/dev/null 2>&1
}

callback_port=27182
command_name=zed
rotate_key=false
verify=true
ssh_host=

while (($#)); do
    case "$1" in
        --port)
            (($# >= 2)) || fail "--port requires a value"
            callback_port=$2
            shift 2
            ;;
        --command)
            (($# >= 2)) || fail "--command requires a value"
            command_name=$2
            shift 2
            ;;
        --rotate-key)
            rotate_key=true
            shift
            ;;
        --no-verify)
            verify=false
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*) fail "unknown option: $1" ;;
        *)
            [[ -z "$ssh_host" ]] || fail "only one SSH host may be specified"
            ssh_host=$1
            shift
            ;;
    esac
done

[[ -n "$ssh_host" ]] || { usage >&2; exit 64; }
case "$ssh_host" in
    *[!A-Za-z0-9._-]*|'') fail "SSH_HOST must be a simple SSH config host name" ;;
esac
case "$command_name" in
    *[!A-Za-z0-9._-]*|'') fail "command name contains unsupported characters" ;;
esac
case "$callback_port" in
    *[!0-9]*|'') fail "port must be numeric" ;;
esac
((callback_port >= 1024 && callback_port <= 65535)) || fail "port must be between 1024 and 65535"

action "Checking prerequisites"
[[ $(uname -s) == Darwin ]] || fail "the installer must run on the Mac that runs Zed"
detail "Operating system: macOS"
for required in ssh ssh-keygen ssh-keyscan awk install perl; do
    command -v "$required" >/dev/null || fail "required command not found: $required"
done
detail "Required commands: available"
[[ -f "$CALLBACK_SOURCE" && -f "$REMOTE_ZED_SOURCE" && -x "$TRANSPORT_SELECTOR" ]] ||
    fail "run this script from a complete repository checkout"
detail "Installer payloads: available"

zed_cli=$(command -v zed || true)
[[ -n "$zed_cli" && "$zed_cli" == /* && -x "$zed_cli" ]] ||
    fail "Zed CLI not found; in Zed run 'cli: install cli binary' first"

mac_user=$(id -un)
case "$mac_user" in
    *[!A-Za-z0-9._-]*|'') fail "local user name contains unsupported characters" ;;
esac
detail "Zed CLI: $zed_cli"
detail "macOS user: $mac_user"

detail "Checking macOS Remote Login"
remote_login_is_listening || fail 'macOS Remote Login is off.
Enable it manually in System Settings > General > Sharing > Remote Login,
limit access to the required user, then rerun the installer.
Full Disk Access for Terminal, Codex, or this installer is not required.
Keep "Allow full disk access for remote users" turned off.'
detail "Listening on 127.0.0.1:22"

# Another connection may already own the configured remote-forward listener.
# Installation must still be able to use the SSH host in that case.
ssh_run() {
    ssh -o ExitOnForwardFailure=no -o LogLevel=ERROR "$@"
}

detail "Checking non-interactive SSH access: $ssh_host"
remote_user=$(ssh -G "$ssh_host" 2>/dev/null | awk 'tolower($1) == "user" { print $2; exit }')
case "$remote_user" in
    *[!A-Za-z0-9._-]*|'') fail "could not determine a safe remote user from ssh -G" ;;
esac
ssh_run -o BatchMode=yes -o ConnectTimeout=10 "$ssh_host" true ||
    fail "non-interactive SSH to $ssh_host failed; establish key-based access first"
detail "Remote user: $remote_user"

action "Checking remote profile compatibility"
ssh_run "$ssh_host" sh -s -- "$ssh_host" <<'REMOTE_PROFILE_CHECK'
    set -eu
    profile_name=$1
    config="$HOME/.config/reverse-remote-zed/config"
    if [ -f "$config" ]; then
        if [ "$(sed -n '1p' "$config")" = 2 ]; then
            installed_profile=$(sed -n '8p' "$config")
        else
            installed_profile=$(sed -n '5p' "$config")
        fi
        if [ -n "$installed_profile" ] && [ "$installed_profile" != "$profile_name" ]; then
            printf 'reverse-remote-zed is already installed for SSH profile %s\n' \
                "$installed_profile" >&2
            exit 1
        fi
    fi
REMOTE_PROFILE_CHECK
detail "Compatible: remote:~/.config/reverse-remote-zed/config"

action "Selecting the safest callback transport"
transport_selection=$("$TRANSPORT_SELECTOR" "$ssh_host" "$callback_port") ||
    fail "could not select a callback transport"
transport=$(printf '%s\n' "$transport_selection" | sed -n '1p')
callback_endpoint=$(printf '%s\n' "$transport_selection" | sed -n '2p')
remote_connector=$(printf '%s\n' "$transport_selection" | sed -n '3p')
extra_transport_config=$(printf '%s\n' "$transport_selection" | sed -n '4p')
[[ -z "$extra_transport_config" ]] || fail "transport selector returned invalid output"

if [[ "$transport" == unix && "$callback_endpoint" == /* && "$remote_connector" == /* ]]; then
    detail "Selected: Unix domain socket"
    detail "Socket: remote:$callback_endpoint"
    detail "Connector: remote:$remote_connector"
elif [[ "$transport" == tcp && "$callback_endpoint" == "$callback_port" && "$remote_connector" == - ]]; then
    detail "Selected: loopback TCP fallback"
    detail "Endpoint: remote:127.0.0.1:$callback_endpoint"
else
    fail "transport selector returned invalid output"
fi

action "Installing the local callback and host profile"
readonly local_base="$HOME/.local/share/reverse-remote-zed"
readonly local_callback_dir="$HOME/.local/libexec/reverse-remote-zed"
readonly profile_file="$local_base/profiles/$ssh_host"
callback_file="$local_callback_dir/callback"
callback_result=Updated
profile_result=Updated
[[ -e "$callback_file" ]] || callback_result=Created
[[ -e "$profile_file" ]] || profile_result=Created
printf -v forced_command '%q %q' "$local_callback_dir/callback" "$ssh_host"
escaped_forced_command=${forced_command//\\/\\\\}
escaped_forced_command=${escaped_forced_command//\"/\\\"}
mkdir -p "$local_base/profiles" "$local_callback_dir" "$HOME/.ssh"
chmod 700 "$HOME/.ssh" "$local_base" "$local_base/profiles" "$local_callback_dir"
install -m 755 "$CALLBACK_SOURCE" "$callback_file"

profile_tmp=$(mktemp "$local_base/profiles/.profile.XXXXXX")
trap 'rm -f "${profile_tmp:-}" "${auth_tmp:-}" "${ssh_config_tmp:-}" "${managed_tmp:-}"' EXIT
printf '%s\n%s\n%s\n%s\n' \
    "$ssh_host" "$remote_user" "$zed_cli" "$escaped_forced_command" > "$profile_tmp"
chmod 600 "$profile_tmp"
mv "$profile_tmp" "$profile_file"
profile_tmp=
detail "$callback_result: local:$callback_file"
detail "$profile_result: local:$profile_file"

action "Ensuring the remote callback identity"
identity_name="id_ed25519_reverse_remote_zed_$ssh_host"
known_hosts_name="known_hosts_reverse_remote_zed_$ssh_host"
host_key_alias="reverse-remote-zed-$ssh_host"
ssh_run "$ssh_host" sh -s -- "$identity_name" "$rotate_key" <<'REMOTE_KEY_SETUP'
    set -eu
    identity_name=$1
    rotate_key=$2
    umask 077
    mkdir -p "$HOME/.local/libexec/reverse-remote-zed" \
        "$HOME/.local/bin" "$HOME/.config/reverse-remote-zed" "$HOME/.ssh"
    key="$HOME/.ssh/$identity_name"
    if [ "$rotate_key" = true ] || [ ! -f "$key" ]; then
        temporary_key="$key.new.$$"
        trap 'rm -f "$temporary_key" "$temporary_key.pub"' EXIT HUP INT TERM
        ssh-keygen -q -t ed25519 -N "" -C reverse-remote-zed -f "$temporary_key"
        mv "$temporary_key" "$key"
        mv "$temporary_key.pub" "$key.pub"
        trap - EXIT HUP INT TERM
        printf '    Created: remote:~/.ssh/%s\n' "$identity_name"
        printf '    Created: remote:~/.ssh/%s.pub\n' "$identity_name"
    else
        printf '    Reused: remote:~/.ssh/%s\n' "$identity_name"
        printf '    Reused: remote:~/.ssh/%s.pub\n' "$identity_name"
    fi
    chmod 600 "$key"
    chmod 644 "$key.pub"
REMOTE_KEY_SETUP

action "Pinning the Mac SSH host keys for the callback"
host_keys=$(ssh-keyscan -T 5 127.0.0.1 2>/dev/null | awk -v alias="$host_key_alias" '
    $2 ~ /^(ssh-|ecdsa-)/ && $3 != "" { print alias, $2, $3 }
')
[[ -n "$host_keys" ]] || fail "could not read the Mac SSH host keys from 127.0.0.1:22"
printf '%s\n' "$host_keys" | ssh_run "$ssh_host" "set -eu
    tmp=\"\$HOME/.ssh/.$known_hosts_name.tmp.\$\$\"
    trap 'rm -f \"\$tmp\"' EXIT HUP INT TERM
    cat > \"\$tmp\"
    chmod 600 \"\$tmp\"
    mv \"\$tmp\" \"\$HOME/.ssh/$known_hosts_name\""
detail "Updated: remote:~/.ssh/$known_hosts_name"
detail "Host key alias: $host_key_alias"

action "Installing the remote Zed wrapper and configuration"
ssh_run "$ssh_host" 'set -eu
    tmp="$HOME/.local/libexec/reverse-remote-zed/.zed.tmp.$$"
    trap '\''rm -f "$tmp"'\'' EXIT HUP INT TERM
    cat > "$tmp"
    chmod 755 "$tmp"
    mv "$tmp" "$HOME/.local/libexec/reverse-remote-zed/zed"' < "$REMOTE_ZED_SOURCE"

ssh_run "$ssh_host" sh -s -- "$ssh_host" "$mac_user" "$transport" \
    "$callback_endpoint" "$remote_connector" "$identity_name" "$known_hosts_name" <<'REMOTE_CONFIG'
    set -eu
    profile_name=$1
    mac_user=$2
    transport=$3
    callback_endpoint=$4
    connector=$5
    identity_name=$6
    known_hosts_name=$7
    config="$HOME/.config/reverse-remote-zed/config"
    if [ -f "$config" ]; then
        if [ "$(sed -n '1p' "$config")" = 2 ]; then
            installed_profile=$(sed -n '8p' "$config")
        else
            installed_profile=$(sed -n '5p' "$config")
        fi
        if [ -n "$installed_profile" ] && [ "$installed_profile" != "$profile_name" ]; then
            printf 'refusing to replace remote profile %s with %s\n' \
                "$installed_profile" "$profile_name" >&2
            exit 1
        fi
    fi
    tmp="$HOME/.config/reverse-remote-zed/.config.tmp.$$"
    trap 'rm -f "$tmp"' EXIT HUP INT TERM
    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' 2 "$mac_user" "$transport" \
        "$callback_endpoint" "$connector" "$identity_name" "$known_hosts_name" \
        "$profile_name" > "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$config"
REMOTE_CONFIG

ssh_run "$ssh_host" "set -eu
    target=\"\$HOME/.local/libexec/reverse-remote-zed/zed\"
    command_path=\"\$HOME/.local/bin/$command_name\"
    if [ -e \"\$command_path\" ] || [ -L \"\$command_path\" ]; then
        current=\$(readlink \"\$command_path\" 2>/dev/null || true)
        [ \"\$current\" = \"\$target\" ] || {
            printf 'refusing to replace existing %s\\n' \"\$command_path\" >&2
            exit 1
        }
    fi
    ln -sfn \"\$target\" \"\$command_path\""
detail "Installed: remote:~/.local/libexec/reverse-remote-zed/zed"
detail "Updated: remote:~/.config/reverse-remote-zed/config"
detail "Linked: remote:~/.local/bin/$command_name"

remote_public_key=$(ssh_run "$ssh_host" "cat \"\$HOME/.ssh/$identity_name.pub\"")
key_material=$(printf '%s\n' "$remote_public_key" | awk 'NF >= 2 { print $1 " " $2; exit }')
case "$key_material" in
    ssh-ed25519\ *) ;;
    *) fail "remote callback public key is invalid" ;;
esac

marker="reverse-remote-zed:$ssh_host"
auth_file="$HOME/.ssh/authorized_keys"
action "Authorizing the restricted callback key on this Mac"
auth_result=Updated
[[ -e "$auth_file" ]] || auth_result=Created
touch "$auth_file"
chmod 600 "$auth_file"
if [[ ! -f "$auth_file.reverse-remote-zed.bak" ]]; then
    cp -p "$auth_file" "$auth_file.reverse-remote-zed.bak"
    detail "Created: local:$auth_file.reverse-remote-zed.bak"
fi
auth_tmp=$(mktemp "$HOME/.ssh/.authorized_keys.XXXXXX")
awk -v marker="$marker" '$NF != marker' "$auth_file" > "$auth_tmp"
printf 'from="127.0.0.1",restrict,command="%s" %s %s\n' \
    "$escaped_forced_command" "$key_material" "$marker" >> "$auth_tmp"
chmod 600 "$auth_tmp"
mv "$auth_tmp" "$auth_file"
auth_tmp=
detail "$auth_result: local:$auth_file"
detail "Restrictions: loopback source, forced command, no forwarding or PTY"

action "Configuring SSH reverse forwarding"
readonly ssh_config="$HOME/.ssh/config"
readonly managed_config="$HOME/.ssh/config.reverse-remote-zed"
ssh_config_result=Updated
managed_config_result=Updated
[[ -e "$ssh_config" ]] || ssh_config_result=Created
[[ -e "$managed_config" ]] || managed_config_result=Created
touch "$ssh_config" "$managed_config"
chmod 600 "$ssh_config" "$managed_config"
if [[ ! -f "$ssh_config.reverse-remote-zed.bak" ]]; then
    cp -p "$ssh_config" "$ssh_config.reverse-remote-zed.bak"
    detail "Created: local:$ssh_config.reverse-remote-zed.bak"
fi

ssh_config_tmp=$(mktemp "$HOME/.ssh/.config.XXXXXX")
printf 'Include ~/.ssh/config.reverse-remote-zed\n' > "$ssh_config_tmp"
awk '$0 != "Include ~/.ssh/config.reverse-remote-zed"' "$ssh_config" >> "$ssh_config_tmp"
chmod 600 "$ssh_config_tmp"
mv "$ssh_config_tmp" "$ssh_config"
ssh_config_tmp=

begin_marker="# BEGIN reverse-remote-zed:$ssh_host"
end_marker="# END reverse-remote-zed:$ssh_host"
managed_tmp=$(mktemp "$HOME/.ssh/.config.reverse-remote-zed.XXXXXX")
awk -v begin="$begin_marker" -v end="$end_marker" '
    $0 == begin { skip = 1; next }
    $0 == end { skip = 0; next }
    !skip { print }
' "$managed_config" > "$managed_tmp"
if [[ -s "$managed_tmp" ]]; then
    printf '\n' >> "$managed_tmp"
fi
if [[ "$transport" == unix ]]; then
    remote_forward="$callback_endpoint 127.0.0.1:22"
else
    remote_forward="127.0.0.1:$callback_endpoint 127.0.0.1:22"
fi
cat >> "$managed_tmp" <<EOF
$begin_marker
Host $ssh_host
    RemoteForward $remote_forward
    ExitOnForwardFailure no
    EnableEscapeCommandline yes
$end_marker
EOF
chmod 600 "$managed_tmp"
mv "$managed_tmp" "$managed_config"
managed_tmp=
detail "$ssh_config_result: local:$ssh_config"
detail "$managed_config_result: local:$managed_config"
if [[ "$transport" == unix ]]; then
    detail "Forward: remote $callback_endpoint -> Mac 127.0.0.1:22"
    manual_forward=$callback_endpoint
else
    detail "Forward: remote 127.0.0.1:$callback_endpoint -> Mac 127.0.0.1:22"
    manual_forward="127.0.0.1:$callback_endpoint"
fi

action "Verifying the end-to-end callback"
if [[ "$verify" == true ]]; then
    remote_doctor="\"\$HOME/.local/bin/$command_name\" --doctor"
    if ! ssh_run "$ssh_host" "$remote_doctor"; then
        printf 'Existing SSH master may predate the forward; retrying on a dedicated connection...\n'
        ssh_run -S none -o ControlMaster=no -o ControlPath=none "$ssh_host" "$remote_doctor" ||
            fail "doctor failed; reconnect to $ssh_host and run $command_name --doctor"
    fi
    detail "Verified or updated: remote:~/.ssh/$known_hosts_name"
else
    detail "Skipped by --no-verify"
fi

cat <<EOF

Installed successfully.

Reconnect with:
  ssh $ssh_host

Then on the remote host:
  $command_name --doctor
  $command_name path/to/file

For a currently open non-multiplexed SSH session, press Enter, type ~C, then:
  -R ${manual_forward}:127.0.0.1:22

Security checklist (does not affect reverse-remote-zed operation):
  - System Settings > General > Sharing > Remote Login: Allow access for Only these users
  - Keep "Allow full disk access for remote users" turned off
  - Full Disk Access for Terminal, Codex, or this installer is not required
EOF
