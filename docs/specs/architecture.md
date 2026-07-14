# reverse-remote-zed 仕様

## ユーザー契約

インストール後、Macから設定済みSSH hostへ通常どおり接続すると、同じSSH transport上に
次のいずれかのreverse forwardが作られる。installerは一時forwardで実際に接続できた場合だけ
Unix domain socketを選び、それ以外はloopback TCPを選ぶ。

```text
remote ~/.local/state/reverse-remote-zed/callback-<profile>.sock
  または 127.0.0.1:<callback-port>
  -> existing Mac-to-remote SSH transport
  -> Mac 127.0.0.1:22
```

リモートの `zed [PATH ...]` は各パスを絶対パスへ変換し、この forward を
通して Mac の sshd へ渡す。Mac の forced command はインストール時に固定
した SSH host と remote user から Zed の `ssh://` URI を組み立て、ローカル
Zed CLI を起動する。

引数なしはカレントディレクトリを開く。複数パスと空白・非 ASCII 文字を
含むパスを扱う。改行を含むパス、Zed CLI option、`--wait`、行・列指定は
扱わない。

`zed --doctor` はファイルを開かず、reverse forward、内側の SSH 認証、
forced command の応答までを検証する。

## インストール契約

`install.sh SSH_HOST` は Mac 上で実行する。次の状態を冪等に構成する。

- `~/.ssh/config` の先頭に専用 config の `Include` 一行
- `~/.ssh/config.reverse-remote-zed` の host 別 managed block
- Mac の callback executable と host 別 profile
- Mac の `authorized_keys` に host 別 forced-command key
- remote のhost別Ed25519 keyとknown_hosts、version付きconfig、wrapper、コマンドsymlink

`bootstrap.sh`はclone不要の入口として、指定GitHub refの単一archiveをHTTPSで
一時ディレクトリへ取得し、引数をそのままinstallerへ渡す。単一snapshotから実行するため
installerとpayloadの世代は混在しない。終了時に一時ファイルを削除し、checkoutやbootstrap
固有の永続ファイルを残さない。デフォルトrefは公開済みcommit SHAへ固定し、環境変数でも
commit SHAまたはtagを指定できる。

既存の remote command path が本プロジェクトの symlink でない場合、
installer は失敗し、置換しない。初回の `~/.ssh/config` 変更前に backup を
一つ保存する。`authorized_keys`も初回変更前にbackupを一つ保存する。

macOS Remote Loginが無効な場合、installerは何も変更せず停止し、System Settingsでの
手動有効化を案内する。installerは`sudo`、`systemsetup`、launchd操作など、Remote Loginを
有効化するための特権コマンドを実行しない。

installerとuninstallerは、確認、ローカル配置、リモート配置、SSH設定、検証または削除を
アクション単位で表示する。各アクションは対象hostやパスと結果を表示するが、秘密鍵の内容や
ユーザーが開くリモートパスは出力しない。永続的なファイルを追加、更新、削除する操作は、
ローカルまたはリモートの区別と対象パスを必ず表示する。一時ファイルはこの表示対象に含めない。

## セキュリティ境界

callback listenerはremote user専用directoryのUnix domain socketを優先し、利用できない
環境ではremoteのloopbackだけにTCP bindする。Mac sshdに登録
する専用鍵は `from="127.0.0.1",restrict,command="..."` により、loopback
以外からの利用、PTY、agent/X11/port forwarding、任意 command を拒否する。

通常 request で remote が制御できる値は絶対パス一件だけである。SSH host、
remote user、Zed CLI path は Mac の所有者だけが書ける profile に固定する。
forced command は `doctor` 以外の original command を拒否する。

remote の callback private key は mode 0600、Mac profile と remote config は
mode 0600 とする。内側のMac SSH host keyはインストール時にloopbackから取得し、profile別
aliasを付けた専用known_hosts fileへ事前に固定する。callbackは`StrictHostKeyChecking=yes`で
固定鍵だけを信頼し、global known_hostsとhost key自動更新は使用しない。

callbackは16KiBを超えるパス、10秒以内にEOFまで完結しない入力、1パス以外の入力を拒否する。
macOS unified logには`doctor`または`open`の
イベントとprofile名だけを記録し、リモートパスは記録しない。`doctor`はMac側profile、
callback、`authorized_keys`と、remote側config、秘密鍵の所有・権限契約を検査する。

installerはRemote Login全体のユーザー許可、Full Disk Access、パスワード認証、
listen addressを自動変更しない。これらは既存のMac向けSSH用途へ影響するため、
Remote Loginを必要ユーザーだけに限定し、Full Disk Accessを無効にする確認項目を表示する。

## 運用上の制約

SSH config の `RemoteForward` は次回の接続から自動適用される。すでに開いて
いる対話接続には、改行直後に `~C` を入力し、表示された `ssh>` prompt で
同じ `-R` 指定を追加できる。installer は対象 Host に
`EnableEscapeCommandline yes` を設定する。

同じhostへの独立したSSH transportを複数開くと、二本目は同じremote portまたはsocket pathを
bindできない。installer は `ExitOnForwardFailure no` を設定し、既存の
transport が listener を所有している場合も、Zedなどの二本目の SSH 接続を失敗
させない。一つ目の transport が callback listener を保持する。既存の ControlMaster
設定で多重化されている場合は競合しない。installer はユーザーの multiplexing
方針を変更しない。

## 鍵のライフサイクル

callback秘密鍵とknown_hostsはSSH host名を含むファイルへ分離する。`--rotate-key`は対象hostの
鍵だけを一時ファイルで生成してから置換する。通常の再インストールは既存host別鍵を再利用する。

remoteのwrapperとconfigはremote account単位で1組である。configにはインストール元のSSH
profile名を記録し、異なるprofile名からの再インストールは既存構成を上書きせず拒否する。

## callback transport選択

installerはremoteの`nc -U`、socket path長、OpenSSH remote streamlocal forward、作成された
socketへのSSH banner接続を一時ControlMasterでprobeする。さらに二本目の独立した接続が同じ
socketを置換できず拒否されることを確認する。全条件を満たす場合だけ`unix`をversion 2 configへ
記録する。socket directoryはremote user所有のmode 0700とする。

sshdがsocketをroot所有のmode 0600で作る環境など、remote userが接続できない場合は`tcp`を
記録する。このfallbackは従来と同じ`127.0.0.1:<callback-port>`だけでlistenする。wrapperは
`unix`では検証済みの絶対pathの`nc -U`を`ProxyCommand`に使い、`tcp`では直接loopbackへ接続する。

旧版の共有鍵は、別profileが利用している可能性があるため移行時に削除しない。各profileを
再インストールすると、その`authorized_keys`エントリはhost別公開鍵へ置換される。
