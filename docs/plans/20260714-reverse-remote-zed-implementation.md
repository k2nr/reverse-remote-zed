# reverse-remote-zed 実装計画

## 目的

macOS のターミナルから確立する既存の `Mac -> remote` SSH 接続に
`RemoteForward` を追加し、リモートシェルの `zed <path>` からローカルの
Zed で SSH リモートファイルまたはディレクトリを開けるようにする。

独自デーモンや HTTP サーバーは導入せず、OpenSSH、macOS の標準 sshd、
Zed CLI だけを使用する。GitHub から第三者が安全にインストールできる
スクリプトと、AI エージェントへ渡せる一行の導入指示を提供する。

## 前提と非目標

- ローカル環境は Zed CLI と OpenSSH を利用できる macOS とする。
- リモート環境は POSIX shell、OpenSSH client、`realpath` を利用できる
  Unix 系 OS とする。
- macOS の「リモートログイン」はユーザーが許可した場合のみ有効化する。
- `--wait`、行・列指定、Windows ローカル、独自の常駐サービスは対象外。
- インストーラーは既存の SSH 設定や同名リモートコマンドを無断で上書き
  しない。

## アクティブチェックアウト

現在の `/Users/kazunorikajihiro/Projects/reverse-remote-zed` を使用する。
開始時点では空ディレクトリだったため、`main` ブランチの Git
リポジトリとして初期化した。別 worktree は作成しない。

## 設計

- `install.sh` がローカル callback、接続プロファイル、制限付き
  `authorized_keys` エントリ、分離された SSH config include を作成する。
- インストーラーは SSH 経由でリモート専用鍵、設定、`zed` ラッパーを
  配置する。
- callback 鍵は `from="127.0.0.1",restrict,command="..."` で制限し、
  任意コマンド実行や転送には利用できないようにする。
- callback はプロファイルで固定された接続先だけを使用し、リモートから
  受け取るのは絶対パス一件だけとする。
- リモート wrapper はパスを正規化し、逆向き転送された localhost ポート
  へ SSH 接続する。callback がパスを URL encode して Zed CLI を呼ぶ。
- `doctor` は Zed を起動せず、トンネル、認証、forced command を検証する。

## タスク

1. callback と remote wrapper を実装し、入力検証と専用 doctor protocol
   を追加する。
2. 冪等な installer/uninstaller を実装し、既存ファイル保護、権限設定、
   SSH config include、Remote Login 検査、E2E doctor を提供する。
3. callback の URI encoding、wrapper のパス受け渡し、異常入力、CLI の
   基本契約をテストする shell test suite を作る。
4. README に仕組み、通常導入、AI エージェント向け一行指示、既存接続へ
   `~C` で forward を追加する方法、制約、アンインストールを記載する。
5. `docs/specs/` にセキュリティ境界と運用契約を記録し、MIT License と
   最小限の開発コマンドを整備する。

## 検証

- `make test`
- `bash -n install.sh uninstall.sh payload/remote-zed tests/run.sh`
- `zsh -n payload/local-callback`
- installer の `--help` と引数エラー確認
- aggregate diff に対する `autoreview --mode local`

実機 E2E は Remote Login の状態と接続可能な SSH ホストに依存するため、
インストーラー自身の doctor を受入確認として提供し、ローカルテストでは
SSH と Zed をスタブ化する。

## 計画レビュー

### Spec compliance

要求された既存 SSH セッション利用、独自サーバー不使用、第三者向け
installer、AI エージェント用一行指示をすべてタスクへ対応付けた。GitHub
repository の作成・push は明示依頼がないため対象外とする。P1 指摘なし。

### Architecture

URI 全体をリモートから渡す設計は callback 鍵の漏えい時に別ホストを
ローカル Zed へ開かせられるため採用しない。固定プロファイルと絶対パス
だけの protocol に限定する。SSH config 本体へ Host block を直接混在
させず、専用 include を一行だけ追加して更新・削除可能にする。P1 指摘
なし。
