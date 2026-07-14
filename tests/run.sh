#!/usr/bin/env bash

set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass_count=0
fail() {
    printf 'not ok - %s\n' "$*" >&2
    exit 1
}
pass() {
    pass_count=$((pass_count + 1))
    printf 'ok %d - %s\n' "$pass_count" "$1"
}
assert_eq() {
    [[ "$1" == "$2" ]] || fail "expected '$2', got '$1'"
}

callback_home="$tmp/callback-home"
mkdir -p "$callback_home/.local/share/reverse-remote-zed/profiles" "$callback_home/.ssh" "$tmp/bin"
cat > "$tmp/bin/zed" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" > "$ZED_CAPTURE"
EOF
chmod +x "$tmp/bin/zed"
printf '%s\n%s\n%s\n%s\n' test-host remote-user "$tmp/bin/zed" 'callback test-host' > \
    "$callback_home/.local/share/reverse-remote-zed/profiles/test-host"
chmod 600 "$callback_home/.local/share/reverse-remote-zed/profiles/test-host"
printf '%s\n' 'from="127.0.0.1",restrict,command="callback test-host" ssh-ed25519 AAAA reverse-remote-zed:test-host' > \
    "$callback_home/.ssh/authorized_keys"
chmod 600 "$callback_home/.ssh/authorized_keys"

doctor_output=$(HOME="$callback_home" SSH_ORIGINAL_COMMAND=doctor \
    "$ROOT/payload/local-callback" test-host)
assert_eq "$doctor_output" "reverse-remote-zed: ok"
pass "local callback doctor"

printf '%s\n' 'from="127.0.0.1",restrict,command="/bin/sh" ssh-ed25519 AAAA reverse-remote-zed:test-host' > \
    "$callback_home/.ssh/authorized_keys"
if HOME="$callback_home" SSH_ORIGINAL_COMMAND=doctor \
    "$ROOT/payload/local-callback" test-host >/dev/null 2>&1; then
    fail "callback doctor accepted a different forced command"
fi
printf '%s\n' 'from="127.0.0.1",restrict,command="callback test-host" ssh-ed25519 AAAA reverse-remote-zed:test-host' > \
    "$callback_home/.ssh/authorized_keys"
pass "local callback doctor verifies the exact forced command"

zed_capture="$tmp/zed-capture"
printf '/tmp/a b/日本.rs\n' | HOME="$callback_home" ZED_CAPTURE="$zed_capture" \
    "$ROOT/payload/local-callback" test-host
uri=$(cat "$zed_capture")
assert_eq "$uri" \
    "ssh://remote-user@test-host:/tmp/a%20b/%E6%97%A5%E6%9C%AC.rs"
pass "local callback encodes a remote path"

if printf '/tmp/one\n/tmp/two\n' | HOME="$callback_home" ZED_CAPTURE="$zed_capture" \
    "$ROOT/payload/local-callback" test-host >/dev/null 2>&1; then
    fail "callback accepted more than one path"
fi
pass "local callback rejects multiple paths"

if printf '/tmp/one\ntrailing' | HOME="$callback_home" ZED_CAPTURE="$zed_capture" \
    "$ROOT/payload/local-callback" test-host >/dev/null 2>&1; then
    fail "callback accepted trailing data after a path"
fi
pass "local callback rejects trailing data"

oversized_path="/$({ head -c 16384 /dev/zero || true; } | tr '\0' x)"
if printf '%s\n' "$oversized_path" | HOME="$callback_home" ZED_CAPTURE="$zed_capture" \
    "$ROOT/payload/local-callback" test-host >/dev/null 2>&1; then
    fail "callback accepted an oversized path"
fi
pass "local callback limits path input size"

if { head -c 16385 /dev/zero | tr '\0' x; } |
    HOME="$callback_home" ZED_CAPTURE="$zed_capture" \
    "$ROOT/payload/local-callback" test-host >/dev/null 2>&1; then
    fail "callback accepted oversized unterminated input"
fi
pass "local callback bounds unterminated input"

chmod 644 "$callback_home/.ssh/authorized_keys"
if HOME="$callback_home" SSH_ORIGINAL_COMMAND=doctor \
    "$ROOT/payload/local-callback" test-host >/dev/null 2>&1; then
    fail "callback doctor accepted unsafe authorized_keys permissions"
fi
chmod 600 "$callback_home/.ssh/authorized_keys"
pass "local callback doctor audits local permissions"

remote_home="$tmp/remote-home"
stub_bin="$tmp/stub-bin"
mkdir -p "$remote_home/.config/reverse-remote-zed" "$remote_home/.ssh" "$stub_bin"
touch "$remote_home/.ssh/id_ed25519_reverse_remote_zed_test-host"
chmod 600 "$remote_home/.ssh/id_ed25519_reverse_remote_zed_test-host"
printf '%s\n' 'reverse-remote-zed-test-host ssh-ed25519 AAAA' > \
    "$remote_home/.ssh/known_hosts_reverse_remote_zed_test-host"
chmod 600 "$remote_home/.ssh/known_hosts_reverse_remote_zed_test-host"
printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' 2 mac-user tcp 27182 - \
    id_ed25519_reverse_remote_zed_test-host known_hosts_reverse_remote_zed_test-host test-host > \
    "$remote_home/.config/reverse-remote-zed/config"
chmod 600 "$remote_home/.config/reverse-remote-zed/config"
cat > "$stub_bin/ssh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" > "$SSH_ARGS_CAPTURE"
last=
for arg in "$@"; do last=$arg; done
if [ "$last" = doctor ]; then
    printf '%s\n' 'reverse-remote-zed: ok'
else
    cat > "$SSH_STDIN_CAPTURE"
fi
EOF
chmod +x "$stub_bin/ssh"

mkdir -p "$tmp/project"
touch "$tmp/project/file with spaces.rs"
SSH_ARGS_CAPTURE="$tmp/ssh-args" SSH_STDIN_CAPTURE="$tmp/ssh-stdin" \
    HOME="$remote_home" PATH="$stub_bin:/usr/bin:/bin" \
    "$ROOT/payload/remote-zed" "$tmp/project/file with spaces.rs"
sent_path=$(cat "$tmp/ssh-stdin")
expected_path=$(realpath "$tmp/project/file with spaces.rs")
assert_eq "$sent_path" "$expected_path"
grep -q -- '-p 27182' "$tmp/ssh-args" || fail "callback port was not passed to ssh"
grep -q -- 'id_ed25519_reverse_remote_zed_test-host' "$tmp/ssh-args" ||
    fail "host-specific callback identity was not passed to ssh"
grep -q -- 'StrictHostKeyChecking=yes' "$tmp/ssh-args" ||
    fail "callback does not require a pinned SSH host key"
grep -q -- 'HostKeyAlias=reverse-remote-zed-test-host' "$tmp/ssh-args" ||
    fail "callback does not use the profile-specific SSH host key alias"
pass "remote wrapper sends one normalized path"

cat > "$stub_bin/nc" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$stub_bin/nc"
printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' 2 mac-user unix \
    "$tmp/callback.sock" "$stub_bin/nc" id_ed25519_reverse_remote_zed_test-host \
    known_hosts_reverse_remote_zed_test-host test-host > \
    "$remote_home/.config/reverse-remote-zed/config"
SSH_ARGS_CAPTURE="$tmp/ssh-args" SSH_STDIN_CAPTURE="$tmp/ssh-stdin" \
    HOME="$remote_home" PATH="$stub_bin:/usr/bin:/bin" \
    "$ROOT/payload/remote-zed" "$tmp/project/file with spaces.rs"
grep -q -- "ProxyCommand=exec $stub_bin/nc -U $tmp/callback.sock" "$tmp/ssh-args" ||
    fail "remote wrapper does not connect through the Unix socket"
pass "remote wrapper supports a Unix socket callback"

printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' 2 mac-user tcp 27182 - \
    id_ed25519_reverse_remote_zed_test-host known_hosts_reverse_remote_zed_test-host test-host > \
    "$remote_home/.config/reverse-remote-zed/config"

doctor_output=$(SSH_ARGS_CAPTURE="$tmp/ssh-args" SSH_STDIN_CAPTURE="$tmp/ssh-stdin" \
    HOME="$remote_home" PATH="$stub_bin:/usr/bin:/bin" \
    "$ROOT/payload/remote-zed" --doctor)
assert_eq "$doctor_output" "reverse-remote-zed: ok"
pass "remote wrapper doctor"

chmod 644 "$remote_home/.ssh/known_hosts_reverse_remote_zed_test-host"
if SSH_ARGS_CAPTURE="$tmp/ssh-args" SSH_STDIN_CAPTURE="$tmp/ssh-stdin" \
    HOME="$remote_home" PATH="$stub_bin:/usr/bin:/bin" \
    "$ROOT/payload/remote-zed" --doctor >/dev/null 2>&1; then
    fail "remote doctor accepted unsafe known_hosts permissions"
fi
chmod 600 "$remote_home/.ssh/known_hosts_reverse_remote_zed_test-host"
pass "remote wrapper doctor audits pinned host keys"

transport_stub_bin="$tmp/transport-stub-bin"
mkdir -p "$transport_stub_bin"
cp "$ROOT/tests/helpers/mock-transport-ssh" "$transport_stub_bin/ssh"
chmod +x "$transport_stub_bin/ssh"

run_transport_case() {
    local mode=$1 expected_transport=$2 expected_endpoint=$3 expected_connector=$4
    local log="$tmp/transport-$mode.log" selection actual_transport actual_endpoint
    local actual_connector control control_dir

    : > "$log"
    selection=$(PATH="$transport_stub_bin:/usr/bin:/bin" \
        MOCK_TRANSPORT_MODE="$mode" MOCK_SSH_LOG="$log" \
        "$ROOT/payload/select-transport" test-host 27182)
    actual_transport=$(printf '%s\n' "$selection" | sed -n '1p')
    actual_endpoint=$(printf '%s\n' "$selection" | sed -n '2p')
    actual_connector=$(printf '%s\n' "$selection" | sed -n '3p')
    assert_eq "$actual_transport" "$expected_transport"
    assert_eq "$actual_endpoint" "$expected_endpoint"
    assert_eq "$actual_connector" "$expected_connector"

    while IFS= read -r control; do
        control_dir=${control%/*}
        [[ ! -e "$control_dir" ]] || fail "transport probe leaked $control_dir"
    done < <(awk '$1 == "CONTROL" { print $2 }' "$log" | sort -u)

    pass "transport selector handles $mode"
}

run_transport_case unix_safe unix \
    /home/test/.local/state/reverse-remote-zed/callback-test-host.sock /usr/bin/nc
run_transport_case unix_unconnectable tcp 27182 -
run_transport_case unix_replaceable tcp 27182 -
run_transport_case no_nc tcp 27182 -

"$ROOT/install.sh" --help >/dev/null
"$ROOT/uninstall.sh" --help >/dev/null
pass "installer command-line help"

archive_root="$tmp/archive-root/reverse-remote-zed-test"
mkdir -p "$archive_root/payload"
cp "$ROOT/install.sh" "$archive_root/install.sh"
cp "$ROOT/payload/local-callback" "$ROOT/payload/remote-zed" \
    "$ROOT/payload/select-transport" "$archive_root/payload/"
tar -czf "$tmp/source.tar.gz" -C "$tmp/archive-root" reverse-remote-zed-test
bootstrap_output=$(REVERSE_REMOTE_ZED_ARCHIVE_URL="file://$tmp/source.tar.gz" \
    "$ROOT/bootstrap.sh" --help)
printf '%s\n' "$bootstrap_output" | grep -q '==> Downloading one repository snapshot' ||
    fail "bootstrap does not report downloads"
printf '%s\n' "$bootstrap_output" | grep -q '==> Extracting the installer snapshot' ||
    fail "bootstrap does not report snapshot extraction"
printf '%s\n' "$bootstrap_output" | grep -q 'Usage: ./install.sh \[OPTIONS\] SSH_HOST' ||
    fail "bootstrap does not forward installer arguments"
bootstrap_temp=$(printf '%s\n' "$bootstrap_output" |
    awk '/Temporary installer:/ { print $3; exit }')
[[ -n "$bootstrap_temp" && ! -e "$bootstrap_temp" ]] ||
    fail "bootstrap did not clean up its temporary installer"
printf '%s\n' "$bootstrap_output" | grep -q "Removed: temporary:$(dirname "$bootstrap_temp")" ||
    fail "bootstrap did not report its temporary directory removal"
if REVERSE_REMOTE_ZED_REF='../unsafe' REVERSE_REMOTE_ZED_ARCHIVE_URL="file://$tmp/source.tar.gz" \
    "$ROOT/bootstrap.sh" --help >/dev/null 2>&1; then
    fail "bootstrap accepted an unsafe source ref"
fi
grep -q 'readonly default_source_ref="11831a06d4f475a50baf8e15ed68e3adb4e6a61f"' \
    "$ROOT/bootstrap.sh" || fail "bootstrap default source is not version-pinned"
pass "bootstrap installs without a repository checkout"

uninstall_home="$tmp/uninstall-home"
mkdir -p "$uninstall_home/.ssh" \
    "$uninstall_home/.local/share/reverse-remote-zed/profiles" \
    "$uninstall_home/.local/libexec/reverse-remote-zed"
printf '%s\n' 'Include ~/.ssh/config.reverse-remote-zed' > "$uninstall_home/.ssh/config"
cat > "$uninstall_home/.ssh/config.reverse-remote-zed" <<'EOF'

# BEGIN reverse-remote-zed:test-host
Host test-host
    RemoteForward 127.0.0.1:27182 127.0.0.1:22
# END reverse-remote-zed:test-host
EOF
printf '%s\n' 'key reverse-remote-zed:test-host' > "$uninstall_home/.ssh/authorized_keys"
touch "$uninstall_home/.local/share/reverse-remote-zed/profiles/test-host"
HOME="$uninstall_home" PATH="$stub_bin:/usr/bin:/bin" \
    SSH_ARGS_CAPTURE="$tmp/uninstall-ssh-args" SSH_STDIN_CAPTURE="$tmp/uninstall-ssh-stdin" \
    "$ROOT/uninstall.sh" test-host > "$tmp/uninstall-output"
[[ ! -e "$uninstall_home/.ssh/config.reverse-remote-zed" ]] ||
    fail "uninstaller retained a whitespace-only managed config"
if grep -q '^Include ~/.ssh/config.reverse-remote-zed$' "$uninstall_home/.ssh/config"; then
    fail "uninstaller retained the Include for an empty managed config"
fi
grep -q "Updated: local:$uninstall_home/.ssh/config (removed managed Include)" \
    "$tmp/uninstall-output" || fail "uninstaller did not report removing the Include"
pass "uninstaller removes Include after the last host block"

grep -q '==> %s' "$ROOT/install.sh" || fail "installer does not format action output"
grep -q 'action "Checking prerequisites"' "$ROOT/install.sh" ||
    fail "installer does not report prerequisite validation"
if grep -Eq 'action "(Validating local prerequisites|Checking macOS Remote Login|Verifying non-interactive SSH access)"' \
    "$ROOT/install.sh"; then
    fail "installer splits prerequisite checks across action sections"
fi
grep -q 'detail "Checking macOS Remote Login"' "$ROOT/install.sh" ||
    fail "installer does not include Remote Login in the prerequisite section"
grep -q 'detail "Checking non-interactive SSH access:' "$ROOT/install.sh" ||
    fail "installer does not include SSH access in the prerequisite section"
grep -q 'Verifying the end-to-end callback' "$ROOT/install.sh" ||
    fail "installer does not report end-to-end verification"
grep -q '==> %s' "$ROOT/uninstall.sh" || fail "uninstaller does not format action output"
grep -q 'Removing the local callback authorization' "$ROOT/uninstall.sh" ||
    fail "uninstaller does not report local cleanup"
grep -q 'Removing the remote wrapper, configuration, and callback identity' "$ROOT/uninstall.sh" ||
    fail "uninstaller does not report remote cleanup"
grep -q 'Created: local:\$auth_file.reverse-remote-zed.bak' "$ROOT/install.sh" ||
    fail "installer does not report the authorized_keys backup path"
grep -q 'Installed: remote:~/.local/libexec/reverse-remote-zed/zed' "$ROOT/install.sh" ||
    fail "installer does not report the remote wrapper path"
grep -q 'Removed if present: remote:~/.ssh/\$identity_name.pub' "$ROOT/uninstall.sh" ||
    fail "uninstaller does not report the remote public key path"
pass "installers report action-level progress"

if grep -Eq 'enable-remote-login|systemsetup|(^|[[:space:]])sudo([[:space:]]|$)' "$ROOT/install.sh"; then
    fail "installer must not enable Remote Login or invoke privileged commands"
fi
grep -q 'Enable it manually in System Settings' "$ROOT/install.sh" ||
    fail "installer does not explain the manual Remote Login prerequisite"
grep -q 'Full Disk Access for Terminal, Codex, or this installer is not required' "$ROOT/install.sh" ||
    fail "installer does not explain that app Full Disk Access is unnecessary"
grep -q 'Keep "Allow full disk access for remote users" turned off' "$ROOT/install.sh" ||
    fail "installer does not recommend disabling remote-user Full Disk Access"
pass "installer leaves Remote Login activation to System Settings"

grep -q 'EnableEscapeCommandline yes' "$ROOT/install.sh" ||
    fail "installer does not enable the OpenSSH escape command line"
grep -q 'ExitOnForwardFailure no' "$ROOT/install.sh" ||
    fail "installer does not tolerate a remote-forward listener owned by another connection"
grep -q 'ssh -o ExitOnForwardFailure=no -o LogLevel=ERROR "$@"' "$ROOT/install.sh" ||
    fail "installer cannot repair an existing fail-fast SSH configuration"
if grep -q 'ExitOnForwardFailure yes' "$ROOT/install.sh"; then
    fail "installer makes competing SSH connections fail on the shared remote-forward port"
fi
grep -q 'auth_file.reverse-remote-zed.bak' "$ROOT/install.sh" ||
    fail "installer does not back up authorized_keys"
grep -q 'ssh-keyscan -T 5 127.0.0.1' "$ROOT/install.sh" ||
    fail "installer does not pin the Mac SSH host keys"
grep -q 'Selecting the safest callback transport' "$ROOT/install.sh" ||
    fail "installer does not select the callback transport"
grep -q 'RemoteForward \$remote_forward' "$ROOT/install.sh" ||
    fail "installer does not configure the selected callback transport"
grep -q 'TRANSPORT_SELECTOR' "$ROOT/install.sh" ||
    fail "installer does not invoke the tested transport selector"
pass "installer preserves callback prerequisites"

grep -q -- '--rotate-key' "$ROOT/install.sh" || fail "installer does not expose key rotation"
grep -q 'id_ed25519_reverse_remote_zed_\$ssh_host' "$ROOT/install.sh" ||
    fail "installer does not use host-specific callback identities"
grep -q 'id_ed25519_reverse_remote_zed_\$ssh_host' "$ROOT/uninstall.sh" ||
    fail "uninstaller does not remove host-specific callback identities"
grep -q '.local/state/reverse-remote-zed' "$ROOT/uninstall.sh" ||
    fail "uninstaller does not remove the remote callback socket directory"
pass "installer manages host-specific callback identities"

if grep -E 'logger .*remote_path' "$ROOT/payload/local-callback" >/dev/null; then
    fail "callback audit log exposes remote paths"
fi
pass "callback audit log excludes remote paths"

printf '1..%d\n' "$pass_count"
