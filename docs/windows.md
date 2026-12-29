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
| `-NotesConfig <パス>` | 機体の `notes.json` にある保存先と、担当する処理の前提を調べる |
| `-DistroName <名前>` | WSL の登録名を指定する（既定は `NixOS`。英数字で始め、以降は英数字と `.` `-` `_` を使える） |
| `-Image <パス>` | 取得した `nixos.wsl` の SHA-256 を配布元の値と照合する |
| `-Location <パス>` | 登録名が未使用で、保存先が存在しないか、どの機体も使っていない空のフォルダーであることを確かめる |

`FAIL` があれば `->` の案内に従って直し、もう一度実行する。`WARN` は対処の要否を判断する。`OPT` は任意のアプリの状態、`NEXT` は次に実行するコマンドを示す。終了コードは `FAIL` がなければ 0、一つでもあれば 1、引数の誤りか確認自体の失敗なら 2 になる。

登録済みの WSL 2 では、`INFO` に仮想ディスクのファイルと、それを置く Windows ボリュームの空きバイト数が出る。`dotfiles-doctor` が示す WSL 内の `/` の空きとは別で、中のファイルを削除しても Windows の空きは増えないことがある。大きな処理の前には、処理中に最も増える分と退避・復旧に必要な分を、保存先ごとに見積もって両方と比べる。Windows の空きが不明なら、`PASS` が並んでいても容量が足りるとは判断できない。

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

本人用の[初回構築](operations.md#新しいpcへの導入)で `dotfiles-bootstrap <機体名> --finish` を実行すると、`~/environment/obsidian-scripts` に設定と導入手順を取得する。ノート本体は含まれない。**保管庫を復元してから、自動実行を有効にする。**

### この PC の保存先と役割を選ぶ

例は C ドライブだけの PC で、ノートを手元に置いて同期し、バックアップは別の PC に任せる場合。`hosts/hardware/laptop.nix` に次のように保存先を指定する。各フォルダーはドライブ名から始め、同じ場所や親子関係になる場所を指定しない。

```nix
{
  dotfiles.workstation.wsl.notes.paths = {
    notes = "C:\\My Notes";
    tools = "C:\\NotesTools";
    drive = "C:\\クラウド\\Vault";
  };
}
```

`hosts/laptop.nix` でどの処理を担当するかを選ぶ。すべて既定は `false`。フォルダーを指定しただけでは同期もバックアップも始まらない。

```nix
{
  imports = [ ./personal.nix ./hardware/laptop.nix ];
  dotfiles.workstation.wsl.notes = {
    enable = true;
    sync = true;
    backup = false;
  };
}
```

どの役割でも PowerShell 7、Obsidian、Vivaldi を入れる。`enable` だけならノートはこの PC でのみ使う。

```powershell
winget install --exact --id Microsoft.PowerShell
winget install --exact --id Obsidian.Obsidian
winget install --exact --id Vivaldi.Vivaldi
```

- `sync` を選ぶ場合だけ、`paths.drive` に同期先を指定する。Google ドライブを使う場合は `winget install --exact --id Google.GoogleDrive` で入れてログインし、そのフォルダーを開けることを確認する。
- `backup` を選ぶ場合だけ、`paths.repository` に restic の保存先を指定する。元の[パスワード](secrets.md#ノートのバックアップ)は SOPS からこの PC に配備する。Windows の DPAPI ファイルを別の PC から写さない。

構成を適用すると `/etc/dotfiles/notes.json` に `notes`、`tools`、`drive`、`repository` が入る。担当しない同期先やバックアップ先は `null` になる。`dotfiles-doctor` の `windows.ps1 -NotesConfig` と `bash notes` が同じ設定を使う。復元前は、保管庫がないために `--finish` の点検が `FAIL` になることがある。保存先を確認してから次に進む。

### 復元と自動実行

1. 既存の自動実行があればタスク スケジューラで無効にし、Obsidian を閉じ、スマホの同期を一時停止する。構成を変えても登録済みの Windows タスクは止まらない。
2. WSL で `cd ~/environment/obsidian-scripts` を実行し、同リポジトリの README に従う。復元元は `drive`（同期先）、`restic`（バックアップ）、`existing`（手元に復元済み）のいずれか。ローカルだけなら先に手元に復元する。
3. 例では `bash notes prepare drive --what-if` で予定を確認し、承認後に `bash notes prepare drive` で復元する。既存のノートを上書きしない。保管庫を開いて最近のノートと復習履歴を確かめる。
4. 同期かバックアップを始める場合は、旧機と他の端末に新しい変更がないことを確認する。双方向の同期では削除も伝わる。
5. `bash notes activate --what-if` で予定を確認し、承認後に `bash notes activate` を実行する。**同期とバックアップを両方やめる場合も実行する。** Windows 側の設定を更新し、使わなくなったタスクを無効にして、同期をやめた場合は手動同期のショートカットも削除する。
6. `dotfiles-doctor` と `bash notes doctor` で点検する。バックアップを担当する場合は `bash notes doctor --check-backup` で実際に世代が読めることも確認する。

同期とバックアップを両方やめるだけなら、`enable = true` のまま `sync` と `backup` を `false` にして構成を適用し、手順 5 を実行する。保管庫が手元になくても止められる。`prepare` は不要。

道具を更新する場合や保存先を変える場合は、先に配置先を使うタスクを無効にし、実行終了を待つ。復元済みの保管庫で `bash notes prepare existing` を実行して手順 4 から続ける。Notes Clipper の配置は `prepare` で行う。Book Props の拡張はストアから入れる。PowerShell を直接起動する旧版のタスクがある場合は、[旧タスクからの移行](https://github.com/YukiIto1999/obsidian-scripts#旧タスクからの移行)に従う。強制同期、`robocopy /MIR`、restic の `forget` や `prune` を承認なしで行わない。
