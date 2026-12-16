import { expect, test } from "bun:test";

// 配備する managed.yml の bash の承認の pattern を、OMP と同じく new RegExp(pattern, flags) にして例に照らす。
// OMP は command 全体と、区切った一つずつの command を照らす。ここの例は区切りの無い一つの command にする
type Rule = { pattern: string; flags?: string };
const managed = Bun.YAML.parse(await Bun.file(process.env.OMP_MANAGED_CONFIG ?? "").text()) as {
  bashInterceptor: { patterns: Rule[] };
};
const rules = managed.bashInterceptor.patterns.map((rule) => new RegExp(rule.pattern, rule.flags ?? ""));

const cases: [command: string, block: boolean][] = [
  // program の名前で選ぶと、他の session が同じ program で動かす process にも当たる
  ["pkill -f python3", true],
  ["pkill node", true],
  ["killall -9 bun", true],
  ["sudo pkill -f 'python3 server.py'", true],
  ["pkill -f /nix/store/abc-nodejs-24/bin/node", true],
  // 絶対パスや PID で自分の process に絞った指定は通す
  ["pkill -f 'python3 /home/nixos/app/server.py'", false],
  ["pkill -f /home/nixos/app/server.py", false],
  ["pkill -P 4242", false],
  ["kill 4242", false],
  // /tmp そのものと、/tmp 直下の glob
  ["rm -rf /tmp", true],
  ["rm -rf /tmp/", true],
  ["rm -rf /tmp/*", true],
  ["rm -f /tmp/build-*", true],
  ['sudo rm -rf "/tmp/"', true],
  // mktemp で作った自分のディレクトリの中は通す
  ["rm -rf /tmp/tmp.Xq3/", false],
  ["rm -rf /tmp/tmp.Xq3/*", false],
  ["rm -rf /tmpfiles", false],
  ["find /tmp -name '*.log' -delete", true],
  ["find /tmp/ -mtime +1 -exec rm {} +", true],
  ["find /tmp -name '*.log'", false],
  ["find /tmp/tmp.Xq3 -delete", false],
  ["git push --no-verify", true],
  ["git -C ../repo push origin main --no-verify", true],
  ["git push origin main", false],
  ["git push --force-with-lease origin HEAD", false],
];

for (const [command, block] of cases) {
  test(`${block ? "止める" : "通す"}: ${command}`, () => expect(rules.some((rule) => rule.test(command))).toBe(block));
}
