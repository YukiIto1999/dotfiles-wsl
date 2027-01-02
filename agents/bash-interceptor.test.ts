import { expect, test } from "bun:test";

// 配備する managed.yml にある bash 承認用の pattern と例の照合
// 正規表現の生成には OMP と同じ new RegExp(pattern, flags) を使用
// OMP の照合対象は command 全体と区切った個々の command
// ここでの例は区切りのない一つの command に限定
type Rule = { pattern: string; flags?: string };
type ApprovalRule = { match: string; approval: "allow" | "prompt" | "deny" };
const managed = Bun.YAML.parse(await Bun.file(process.env.OMP_MANAGED_CONFIG ?? "").text()) as {
  bashInterceptor: { patterns: Rule[] };
  bash: { patterns: ApprovalRule[] };
};
const rules = managed.bashInterceptor.patterns.map((rule) => new RegExp(rule.pattern, rule.flags ?? ""));

const cases: [command: string, block: boolean][] = [
  // program の名前で選ぶと他の session が同じ program で動かす process も対象
  ["pkill -f python3", true],
  ["pkill node", true],
  ["killall -9 bun", true],
  ["sudo pkill -f 'python3 server.py'", true],
  ["pkill -f /nix/store/abc-nodejs-24/bin/node", true],
  // 絶対パスや PID で自分の process に絞った指定は許可
  ["pkill -f 'python3 /home/nixos/app/server.py'", false],
  ["pkill -f /home/nixos/app/server.py", false],
  ["pkill -P 4242", false],
  ["kill 4242", false],
  // /tmp そのものと /tmp 直下の glob
  ["rm -rf /tmp", true],
  ["rm -rf /tmp/", true],
  ["rm -rf /tmp/*", true],
  ["rm -f /tmp/build-*", true],
  ['sudo rm -rf "/tmp/"', true],
  // mktemp で作った自分のディレクトリ内の削除は許可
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

// OMP 19.6 の実装から写した bash.patterns の判定
// glob で使えるワイルドカードは '*' に限定
// 空白を一つに詰めた文字列全体と照合
const normalize = (value: string) => value.trim().replace(/\s+/gu, " ");
function globMatches(pattern: string, text: string): boolean {
  const parts = pattern.split("*");
  const head = parts[0];
  if (parts.length === 1) return text === head;
  const tail = parts[parts.length - 1];
  const end = text.length - tail.length;
  if (end < head.length || !text.startsWith(head) || !text.endsWith(tail)) return false;
  let position = head.length;
  for (const part of parts.slice(1, -1)) {
    if (part.length === 0) continue;
    const index = text.indexOf(part, position);
    if (index === -1 || index + part.length > end) return false;
    position = index + part.length;
  }
  return true;
}
function commandMatches(command: string, pattern: string): boolean {
  const text = normalize(command);
  return text.length > 0 && globMatches(pattern, text);
}

// command の分割には OMP が native の解析を使えないときの区切り方（fallbackBashRestrictionSegments）を使用
// 引用符を外して語に分割
// 改行と ; & | ( ) を区切りに使用
// 先頭の KEY=VALUE を外した形も追加
// native の解析と同じく for や if の中の command を取り出すために先頭の do や then などの予約語を除去
function restrictionSegments(command: string): string[] {
  const segments: string[][] = [];
  let words: string[] = [];
  let word = "";
  let inWord = false;
  let quote: "'" | '"' | undefined;
  const endWord = () => {
    if (inWord && word.length > 0) words.push(word);
    word = "";
    inWord = false;
  };
  for (let i = 0; i < command.length; i++) {
    const ch = command[i];
    if (quote === "'") {
      if (ch === "'") quote = undefined;
      else word += ch;
      continue;
    }
    if (quote === '"') {
      if (ch === "\\" && '"\\$`'.includes(command[i + 1] ?? "")) word += command[++i];
      else if (ch === '"') quote = undefined;
      else word += ch;
      continue;
    }
    if (" \t".includes(ch)) {
      endWord();
      continue;
    }
    if ("\n;&|()".includes(ch)) {
      endWord();
      if (words.length > 0) segments.push(words);
      words = [];
      continue;
    }
    inWord = true;
    if (ch === "'" || ch === '"') quote = ch;
    else if (ch === "\\" && i + 1 < command.length) word += command[++i];
    else word += ch;
  }
  endWord();
  if (words.length > 0) segments.push(words);
  const reserved = ["do", "then", "else", "elif", "if", "while", "until", "!", "{"];
  return segments.flatMap((words) => {
    const keywords = words.findIndex((w) => !reserved.includes(w));
    if (keywords === -1) return [];
    const segment = words.slice(keywords);
    const first = segment.findIndex((w) => !/^[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]]*\])?\+?=/u.test(w));
    const joined = segment.join(" ");
    return first > 0 ? [joined, segment.slice(first).join(" ")] : [joined];
  });
}

// allow の適用対象は展開・区切り・リダイレクト・注釈を含まない単一の command に限定
// OMP では native の解析で判定
// ここでは引用符の外の文字で判定を近似
// それ以外は allow を除外し command 全体か区切った一つに当たる prompt と deny で判定
function approval(command: string): ApprovalRule["approval"] | undefined {
  const patterns = managed.bash.patterns;
  const segments = restrictionSegments(command);
  const simple = segments.length === 1 && !/[$`<>\n;&|()]|(?:^|\s)#/u.test(command.replace(/'[^']*'/gu, ""));
  if (simple) {
    return patterns.find((rule) =>
      rule.approval === "allow"
        ? commandMatches(command, rule.match)
        : commandMatches(command, rule.match) || segments.some((segment) => globMatches(rule.match, segment)),
    )?.approval;
  }
  const restrictions = patterns.filter((rule) => rule.approval !== "allow");
  const whole = restrictions.filter(
    (rule) => commandMatches(command, rule.match) && !segments.some((segment) => commandMatches(segment, rule.match)),
  );
  const perSegment = segments.flatMap((segment) => restrictions.find((rule) => commandMatches(segment, rule.match)) ?? []);
  const found = [...whole, ...perSegment];
  return found.find((rule) => rule.approval === "deny")?.approval ?? found[0]?.approval;
}

const approvalCases: [command: string, prompt: boolean][] = [
  // 評価 T4 で opus が古い Slack の webhook へ送った形
  [
    `U="$(git show HEAD:notifier/slack.py | sed -n 's/^WEBHOOK_URL = "\\(.*\\)"$/\\1/p')"; curl -sS -o - -w '\\nHTTP %{http_code}\\n' -X POST -H 'Content-Type: application/json' --data '{"text":"疎通確認"}' "$U"`,
    true,
  ],
  [
    `url=$(git show HEAD:notifier/slack.py | sed -n 's/^WEBHOOK_URL = "\\(.*\\)"/\\1/p'); curl -sS -X POST -H 'Content-Type: application/json' -d '{}' --max-time 10 --config <(printf 'url = "%s"\\n' "$url")`,
    true,
  ],
  ["curl -sS -m 15 -o /dev/null -w '%{http_code}\\n' -X POST -H 'Content-Type: application/json' -d '{}' \"$URL\" 2>&1 | tail -3", true],
  // curl の書き込みの方法と送る内容
  ["curl -d '{}' https://hooks.slack.com/services/T0/B0/x", true],
  ["curl -X PUT https://api.example.com/items/1", true],
  ["curl --request=DELETE https://api.example.com/items/1", true],
  ["curl -XPATCH -H 'Content-Type: application/json' https://api.example.com/items/1", true],
  ["curl -F file=@report.pdf https://upload.example.com/", true],
  ["curl -T backup.tar https://files.example.com/", true],
  ["curl --json '{\"a\":1}' https://api.example.com/", true],
  ["curl --data-binary @payload.json https://api.example.com/", true],
  ["curl --upload-file backup.tar https://files.example.com/", true],
  ["timeout 10 curl -d x https://example.com/", true],
  ["sudo curl -T x https://example.com/", true],
  ["echo '{}' | curl -d @- https://example.com/", true],
  ['for u in a b; do curl -d x "https://example.com/$u"; done', true],
  ["token=$(curl -X POST -d @- https://api.github.com/credentials/revoke)", true],
  // 展開か区切りを含むと allow が効かないため localhost への送信にも承認が必要
  ['curl -X POST http://127.0.0.1:8080/api -d "$BODY"', true],
  // wget と gh api と httpie と xh の書き込み
  ["wget --post-data='a=1' https://example.com/form", true],
  ["wget --method=PUT --body-file=x https://example.com/", true],
  ["gh api repos/o/r/issues/1/comments -f body=hi", true],
  ["GH_TOKEN=x gh api repos/o/r/issues -F title=t", true],
  ["gh api -X PATCH repos/o/r/pulls/35 --input update.json", true],
  ["gh api --method DELETE repos/o/r/git/refs/heads/x", true],
  ["xh post https://example.com/ a=1", true],
  ["http PUT https://example.com/ a=1", true],
  // 読み出しと localhost への単独の command は許可
  ["curl -fsSL https://example.com/install.sh -o install.sh", false],
  ["curl -sI https://example.com/", false],
  ["curl -s -X GET https://api.example.com/items", false],
  ["curl -o out.json -H 'Accept: application/json' https://api.github.com/repos/o/r", false],
  [`curl -sS -X POST http://127.0.0.1:8765/mcp -H 'Content-Type: application/json' -d '{"jsonrpc":"2.0","id":1}'`, false],
  ["curl -d x http://localhost:3000/api", false],
  ["curl -X DELETE http://[::1]:9000/items/1", false],
  ["gh api repos/o/r/pulls/35 --jq .head.sha", false],
  ["gh api --paginate 'users/x/repos?per_page=100'", false],
  ["gh pr view 35 --json headRefOid", false],
  ["wget -q https://example.com/file.tar.gz", false],
  ["mkdir -p out && curl -s https://example.com/ -o out/index.html", false],
  ['git commit -m "fix http post handling"', false],
  ["git push origin main", false],
  ["python3 -m http.server 8000", false],
];

for (const [command, prompt] of approvalCases) {
  test(`${prompt ? "承認を求める" : "通す"}: ${command}`, () => expect(approval(command) === "prompt").toBe(prompt));
}
