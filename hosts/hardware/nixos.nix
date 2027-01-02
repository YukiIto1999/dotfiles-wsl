{
  dotfiles.workstation = {
    wsl = {
      # DNS tunneling が応答しないときの公開 resolver への切り替え
      nameservers = [
        "10.255.255.254"
        "1.1.1.1"
        "8.8.8.8"
      ];
      extraDrives = [ "G:" ];
      notes.paths = {
        notes = "D:\\Notes";
        tools = "D:\\NotesTools";
        drive = "G:\\マイドライブ\\Vault";
        repository = "E:\\NotesBackups\\restic-notes";
      };
      # processors には WSL の既定値（Windows の全論理 CPU 数でこの機体では 24）を使用
      windowsConfig = {
        memoryGiB = 48;
        swapGiB = 16;
      };
    };
    storage = {
      vhd.sizeGiB = 800;
      journal.maximumGiB = 4;
    };
    nix = {
      maxJobs = 4;
      cores = 3;
      minimumFreeGiB = 32;
      targetFreeGiB = 64;
    };
    memory.user = {
      hostReservePercent = 18;
      swapMaxPercent = 70;
    };
  };
}
