# 透過的セキュリティ強化 実装計画

## 目的

通常の `zed PATH` 操作や追加の確認入力を増やさず、callback鍵の分離、入力防御、
監査可能性、`doctor`の検査範囲を強化する。

## 前提と非目標

- 現在の `main` ブランチを使用し、worktreeは作成しない。
- Remote Loginの「Only these users」とFull Disk AccessはmacOS UIの管理対象であり、
  インストーラーは安全な確認方法を表示するが、ユーザーの共有設定を暗黙に変更しない。
- `ListenAddress`、パスワード認証、keyboard-interactive認証は既存のMac向けSSH用途を
  壊し得るため、自動変更しない。
- 通常利用を拒否し得るレート制限、パスルート制限、短期の鍵有効期限は導入しない。

## 今回追加する変更

通常操作を維持したまま、監査で確認された次の対策を追加する。

1. Mac sshdのhost keyをインストール時にremoteへ固定し、TOFUを廃止する。
2. callback入力を16KiBと絶対10秒期限で読み、EOFを含むprotocol全体を検証する。
3. clone不要bootstrapは同一refの単一archiveだけを取得し、世代混在を防ぐ。
4. remote doctorはconfig、秘密鍵、known_hostsの所有者・modeを検査する。
5. 同一remote accountへ異なるSSH aliasを上書きしようとした場合は変更前に拒否する。

6. 一時forwardでUnix domain socketへの実接続をprobeし、利用可能なら自動選択する。
   sshdが接続不能なowner/modeでsocketを作る環境はloopback TCPへ自動fallbackする。

対話SSHだけへのforward設定と完全なrollback transactionは、環境差を含む実機検証が
必要なため今回の範囲外とする。

## 既に実装済みの変更

1. リモートのcallback鍵をSSHホスト別ファイルへ分離し、選択的に失効できるようにする。
2. `--rotate-key`を追加し、必要時だけ対象ホストの鍵を安全に再生成できるようにする。
3. callbackの入力パスを16KiB以下に制限し、ログにはパスを残さずイベントだけを記録する。
4. callbackの`doctor`でMac側profile・callback・`authorized_keys`制限を検査する。
5. リモート`doctor`でconfig・秘密鍵の権限を検査し、callbackの監査結果を表示する。
6. インストール完了時に、Remote Loginのユーザー限定とFull Disk Access無効化を確認する
   セキュリティチェックリストを表示する。
7. uninstallerは対象ホストの鍵だけを削除し、旧バージョンの共有鍵は自動削除しない。
8. テストと仕様・READMEを新しい契約に合わせる。

## 移行

既存インストールは同じinstallコマンドの再実行で、共有鍵からホスト別鍵へ移行する。
旧共有鍵は、別ホストの旧構成が利用している可能性があるため残す。新しいprofileの
`authorized_keys`行はホスト別公開鍵へ置換される。

## 検証

- `make test`
- shell構文検査
- callbackの入力上限、監査成功・失敗、パス非記録ログをモックで確認
- リモートdoctorの権限検査とホスト別identity利用をモックで確認
- installer/uninstaller内のホスト別鍵パスとrotation契約を確認
- aggregate diffの手動セキュリティレビュー

## 計画レビュー

- 仕様適合: 日常操作を変えず、既存の安全なforced-command経路を強化する。
- 移行安全性: 旧共有鍵を即時削除しないため、ほかの既存profileを破壊しない。
- 設計: OS全体のsshd設定を自動変更せず、本ツールが所有する鍵・設定・実行経路に限定する。
- P1指摘: なし。
- 受容する制約: Remote Login全体の公開範囲は自動強制せず、ユーザー確認項目として残る。
