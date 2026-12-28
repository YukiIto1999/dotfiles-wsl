{ config, pkgs, ... }:

{
  # 生成物が固定した依存の版が registry で取り下げられても、準備の入力は変わらない。
  dotfiles.toolchain.projectChecks.contract-generator-registry = {
    description = "contract-generator の生成物が固定する依存の取り下げの照合";
    directory = "${config.dotfiles.workstation.homeDir}/projects/libraries/contract-generator";
    repository = "https://github.com/YukiIto1999/contract-generator.git";
    command = "npm run --silent audit:registry";
    packages = [ pkgs.nodejs_24 ];
  };
}
