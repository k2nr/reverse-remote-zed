# reverse-remote-zed

## Description

`reverse-remote-zed` lets you run `zed` in a remote SSH shell and open the
remote file or directory in Zed on your Mac.

It bridges the missing path from a remote terminal back to the local Zed CLI
using OpenSSH only. It does not require a custom server or a persistent daemon.

> [!NOTE]
> Local environments other than macOS are not currently supported. The remote
> host may run Linux or another Unix-like operating system.

## Usage

After installation, reconnect to the remote host. Run `zed` in the remote shell
with the path you want to open:

```sh
zed .
zed src/main.rs
zed "path with spaces/file.rs"
```

The command opens the specified remote directory or file in Zed running on your
Mac. With no path, `zed .` opens the current remote directory. To verify the
connection without opening anything, run `zed --doctor`.

## Installation

Before running the installer, enable macOS Remote Login manually:

1. Open **System Settings > General > Sharing**.
2. Turn on **Remote Login**, then open its details.
3. Under **Allow access for**, select **Only these users** and add the Mac user
   that will run Zed.
4. Keep **Allow full disk access for remote users** turned off.

Replace `my-server` with a `Host` name from `~/.ssh/config`, then run this on
your Mac:

```sh
curl -fsSL https://raw.githubusercontent.com/k2nr/reverse-remote-zed/11831a06d4f475a50baf8e15ed68e3adb4e6a61f/bootstrap.sh | REVERSE_REMOTE_ZED_REF=11831a06d4f475a50baf8e15ed68e3adb4e6a61f bash -s -- my-server
```

## How It Works

### Connection Flow

The installer adds a reverse forward to the existing SSH connection from your
Mac to the remote host:

```text
remote: zed path
  -> remote callback over a private Unix socket
     or 127.0.0.1:<callback-port> as a fallback
  -> existing Mac-to-remote SSH connection (RemoteForward)
  -> Mac: 127.0.0.1:22 (macOS Remote Login)
  -> restricted forced command
  -> local Zed: zed ssh://<ssh-host>:/absolute/path
```

The remote `zed` wrapper converts each path to an absolute path and sends it
through the reverse forward. The forced command on the Mac combines that path
with the SSH host profile created during installation, then invokes the local
Zed CLI with an `ssh://` URI.

The installer prefers a Unix domain socket owned by the remote user. If the
remote OpenSSH or `nc` implementation cannot use one safely, it falls back to a
TCP listener bound only to the remote loopback interface.

### Components Installed

For each SSH host, the installer configures:

- a managed `RemoteForward` entry in the Mac's SSH configuration;
- a dedicated callback key, known-hosts file, and profile;
- a restricted `authorized_keys` entry for macOS Remote Login; and
- a remote `zed` wrapper and its configuration.

Running the installer again updates the managed files without replacing an
unrelated remote command. `zed --doctor` checks the forward, callback
authentication, forced command, file ownership, and permissions end to end.

### Security Model

The callback key is restricted to connections from `127.0.0.1` and to one
forced command. It cannot start a shell or request PTY, agent, X11, or port
forwarding. The Mac's SSH host key is pinned during installation instead of
being trusted on first use, and callback credentials are isolated per SSH host.

Requests are limited to one absolute path, a maximum input size of 16 KiB, and
a 10-second read deadline. Logs record the operation and profile, but not the
remote path.

macOS Remote Login must be enabled for the callback. The installer does not
change its system-wide access or Full Disk Access settings automatically.

### Operational Constraints

The remote environment must be Unix-like and provide OpenSSH, a POSIX shell,
and `realpath`. The Mac must have Zed CLI, OpenSSH, and macOS Remote Login, and
the configured host must already support non-interactive key-based SSH access.

An SSH config change applies to new connections. With multiple independent SSH
connections to the same host, only one can own the callback listener; other
connections remain usable. Existing SSH multiplexing settings are preserved.

The wrapper supports no argument, one or more paths, spaces, and non-ASCII
characters. It does not support paths containing newlines, Zed CLI options,
`--wait`, or line-and-column suffixes.

For the complete technical contract, see the
[architecture specification](docs/specs/architecture.md).

## License

Licensed under the [MIT License](LICENSE).
