# 別の PC にも持っていく設定
# 定時の送信と Windows のノート連携は機体ごとに選択
{
  dotfiles.workstation.profile = "personal";
  dotfiles.toolchain.git.scopedIdentities.work = [ "~/projects/business/" ];
}
