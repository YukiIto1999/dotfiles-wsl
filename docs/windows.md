# Windows の準備

Windows で WSL 2 を使えるようにし、NixOS-WSL を登録する。登録済みなら[初回構築](operations.md#新しいpcへの導入)へ進む。Windows 用アプリとノートは必要な機体だけで設定する。

## Windows の状態を調べる

Windows 付属の PowerShell 5.1 で、確認用のスクリプトを一時フォルダーに取得して実行する。`windows.ps1` はレジストリやファイルなどを読むだけで、アプリの導入、設定の変更、WSL の起動はしない。

```powershell
Invoke-WebRequest -UseBasicParsing -OutFile "$env:TEMP\dotfiles-windows.ps1" `
  -Uri https://raw.githubusercontent.com/YukiIto1999/dotfiles-wsl/main/workstation/wsl/windows.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\dotfiles-windows.ps1"
```

WSL 側にリポジトリを取得した後は、次のように実行できる。起動後は `dotfiles-doctor` が適用済みのスクリプトで同じ項目を調べる。

```bash
/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass \
  -File "$(wslpath -w ~/environment/dotfiles-wsl/workstation/wsl/windows.ps1)"
```

| 引数 | 働き |
|---|---|
| なし | WSL 2 の前提と登録状況、保留中の再起動、`.wslconfig` と任意のアプリの有無を調べる |
| `-Notes` | Windows にノートを置くための前提と配置も調べる |
| `-DistroName <名前>` | WSL の登録名を指定する（既定は `NixOS`。英数字で始め、以降は英数字と `.` `-` `_` を使える） |
| `-Image <パス>` | 取得した `nixos.wsl` の SHA-256 を配布元の値と照合する |
| `-Location <パス>` | 登録名が未使用で、保存先が存在しないか、どの機体も使っていない空のフォルダーであることを確かめる |

`FAIL` があれば `->` の案内に従って直し、もう一度実行する。`WARN` は対処の要否を判断する。`OPT` は任意のアプリの状態、`NEXT` は次に実行するコマンドを示す。終了コードは `FAIL` がなければ 0、一つでもあれば 1、引数の誤りか確認自体の失敗なら 2 になる。

## WSL 2 の前提

次の四つが必要になる。

- x64 の Windows 11、またはビルド 19041（バージョン 2004）以降の Windows 10
- UEFI で有効にした CPU の仮想化（Intel VT-x、AMD SVM）
- Windows の機能「仮想マシン プラットフォーム」
- WSL パッケージ（`C:\Program Files\WSL\wsl.exe`）。System32 にある付属の `wsl.exe` だけでは足りない。

管理者の PowerShell で次を実行すると、ディストリビューションを入れずに WSL を導入できる。パッケージだけがなければ `winget install --exact --id Microsoft.WSL` でもよい。

```powershell
wsl.exe --install --no-distribution
```

機能を有効にすると Windows の再起動が要る。再起動と `wsl.exe --shutdown` は WSL のセッションをすべて止めるので、作業中のセッションがないことを確かめ、利用者の承認を得てから行う。

## NixOS-WSL の登録

1. NixOS-WSL のリリース [2605.7.2](https://github.com/nix-community/NixOS-WSL/releases/tag/2605.7.2) から x86_64 の `nixos.wsl` を取得する（`nixos.aarch64.wsl` ではない）。このリポジトリの `nixos-wsl` と同じ 26.05 系列である。

   ```powershell
   $ProgressPreference = 'SilentlyContinue'  # PowerShell 5.1 は進捗の表示で取得が大きく遅くなる
   Invoke-WebRequest -UseBasicParsing -OutFile "$env:USERPROFILE\Downloads\nixos.wsl" `
     -Uri https://github.com/nix-community/NixOS-WSL/releases/download/2605.7.2/nixos.wsl
   ```

2. WSL の登録名を `dotfiles.workstation.wsl.distroName`（既定は `NixOS`）に合わせる。仮想ディスクが大きくなっても足りるドライブを選び、未使用のフォルダーを指定する。以下の `D:\Wsl\NixOS` は例。
3. イメージと保存先を照合する。SHA-256 が `e7180ad555fdcb8e1e057e2ef056de467603a5e502ff8531053738371be3f6b9` と一致し、登録名と保存先が空いていて、ほかに `FAIL` がなければ、`NEXT` に登録コマンドが出る。一致しないイメージは使わずに取得し直す。

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\dotfiles-windows.ps1" `
     -DistroName NixOS -Image "$env:USERPROFILE\Downloads\nixos.wsl" -Location D:\Wsl\NixOS
   ```

4. `NEXT` のコマンドで登録し、利用者 `nixos` で入る。

   ```powershell
   wsl.exe --import 'NixOS' 'D:\Wsl\NixOS' "$env:USERPROFILE\Downloads\nixos.wsl" --version 2
   wsl.exe --distribution 'NixOS' --user nixos
   ```

5. 続きは[運用](operations.md#新しいpcへの導入)の WSL 側の手順で行う。

既に同じ登録名があると、通常の点検では `PASS`、新規登録用に `-Location` を指定したときは `FAIL` になる。既存の環境を使うか、別の名前と保存先を選ぶ。`wsl.exe --unregister` は仮想ディスクごとデータを消すので、入れ直すときも先に[データの復旧](recovery.md)で引き継ぎを済ませ、承認を得てから行う。

配布版を更新するときは、`windows.ps1` の `$release` と `$imageSha256` と、この節の版と値をそろえる。

## .wslconfig

WSL の中で `dotfiles-wsl-config` を実行すると、機体に合わせた推奨値が表示される。Windows の `%USERPROFILE%\.wslconfig` と見比べて、必要な項目だけ手で反映する。自動では書き換えない。

作業中のセッションがないときに `wsl.exe --shutdown` すると次の起動から設定が効く。`defaultVhdSize` は新しく作る仮想ディスクにだけ効き、登録済みのものの上限は変わらない。

## Windows の開発用アプリ

どれも任意で、`OPT` に有無が出る。使い方は[道具の使い方](tools.md)にある。

| アプリ | 用途 | 導入 |
|---|---|---|
| [Orca](https://github.com/stablyai/orca) | 作業ツリーとエージェントの端末の管理、`orca computer` によるウィンドウの操作 | `winget install --exact --id StablyAI.Orca` |
| Chrome | 本人のログインが必要な画面を OMP から操作する（[ブラウザ](tools.md#browser)） | `winget install --exact --id Google.Chrome` |
| Anode | 利用者の入力と分けて Windows アプリを動かす（[Windows の画面](tools.md#windows-の画面)） | リンク先の手順で指定の配布物を入れる |

Anode の `setup` は RDP と Windows の子セッションを有効にし、既存の接続を切る場合がある。まず WSL から `anode doctor --json` で状態を確かめ、`setup` は影響を示して承認を得てから行う。

### Chrome と OMP の接続

Windows の Chrome 拡張機能から WSL の `omp` を起動するために、ネイティブホストを登録する。`omp browser relay host` に登録済みのファイルのパスが出ていれば、次の手順は不要。

1. WSL で `omp browser-relay install --no-chrome` を実行し、拡張機能を `~/.omp/browser-relay/extension` に置く。
2. Chrome の `chrome://extensions` でデベロッパー モードを有効にし、「パッケージ化されていない拡張機能を読み込む」で `\\wsl.localhost\NixOS\home\nixos\.omp\browser-relay\extension` を選ぶ。表示された拡張機能の ID を控える。
3. Windows の PowerShell でネイティブホストを登録する。`NixOS` は登録名、`nixos` は WSL の利用者に合わせる。

   ```powershell
   $extensionId = '<控えた ID>'
   $dir = Join-Path $env:USERPROFILE '.omp\browser-relay-host'
   New-Item -ItemType Directory -Force -Path $dir | Out-Null
   Set-Content -Encoding ASCII -Path "$dir\sh.omp.browser.cmd" -Value @(
     '@echo off'
     '"%SystemRoot%\System32\wsl.exe" -d NixOS --cd /home/nixos --exec /home/nixos/.local/share/dotfiles-agent/bin/omp browser-relay native-host'
   )
   @{
     name = 'sh.omp.browser'
     description = 'omp browser native messaging host (runs omp inside WSL NixOS)'
     path = "$dir\sh.omp.browser.cmd"
     type = 'stdio'
     allowed_origins = @("chrome-extension://$extensionId/")
   } | ConvertTo-Json | Set-Content -Encoding ASCII -Path "$dir\sh.omp.browser.json"
   reg.exe add 'HKCU\Software\Google\Chrome\NativeMessagingHosts\sh.omp.browser' /ve /t REG_SZ /d "$dir\sh.omp.browser.json"
   ```

   `reg.exe add` は `/f` を付けないので、既に値があれば上書きの前に確かめる。

4. `chrome://extensions` で拡張機能を再読み込みする。

## Windows のノート

ノートを置く機体では、Obsidian の保管庫（`D:\Notes`）を Google ドライブ経由でスマホと同期し、毎晩 `E:\NotesBackups\restic-notes` へバックアップする。本人用の[初回構築](operations.md#新しいpcへの導入)で `dotfiles-bootstrap <機体名> --finish` を実行すると、設定と導入手順を `~/environment/obsidian-scripts` に取得する。ノート本体は含まれない。

`dotfiles.workstation.wsl.notes = true` を指定した機体では、`dotfiles-doctor` がリポジトリの配置に加えて `windows.ps1 -Notes` で Windows 側も調べる。前提が欠けていれば `FAIL`、同期やバックアップの導入がまだなら `WARN` を示す。復元を終えたら `dotfiles-doctor` で再点検する。

| 前提 | 導入 |
|---|---|
| PowerShell 7 | `winget install --exact --id Microsoft.PowerShell` |
| Obsidian | `winget install --exact --id Obsidian.Obsidian` |
| Google ドライブ（`G:`） | `winget install --exact --id Google.GoogleDrive` の後にログインする |
| 保管庫（`D:\Notes`） | Google ドライブの保管庫から写すか、restic のバックアップから戻す |
| バックアップ用ディスク（`E:`） | 外付けディスクを `E:` で接続する |

前の PC から引き継ぐときは、次を守る。

- restic のパスワードは Windows の DPAPI で暗号化してあり、前の PC のファイルを写しても使えない。`obsidian-scripts` の手順で作り直し、値は SOPS の `notes/restic_password` と同じにする（[ノートのバックアップ](secrets.md#ノートのバックアップ)）。パスワードをコマンドの引数やログに書かない。
- バックアップから戻すときは、WSL から `--no-lock snapshots` で内容を確かめてから復元する。

`obsidian-scripts` の `install.ps1` は道具を取得して `D:\NotesTools` に配置し、タスクとデスクトップのショートカットを登録する。同期は双方向なので、保管庫を戻して内容を確かめた後で有効にする。まず `-WhatIf` で変更内容を確かめる。

```powershell
$repo = '\\wsl.localhost\NixOS\home\nixos\environment\obsidian-scripts'
pwsh -NoProfile -ExecutionPolicy Bypass -File "$repo\install.ps1" -WhatIf
```

承認を得た後でだけ、同じコマンドから `-WhatIf` を外す。保管庫を上書きしたり消したりする同期（Unison の強制、`robocopy /MIR` など）と、restic の世代の削除（`forget`、`prune`）は、承認を得ずに行わない。
