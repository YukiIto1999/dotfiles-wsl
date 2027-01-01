{ writeShellApplication }:

writeShellApplication {
  name = "dotfiles-disk-queue";
  text = builtins.readFile ./impl/disk-queue.sh;
}
