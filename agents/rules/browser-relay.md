---
description: 利用者の Chrome を操作する browser.open の確認
condition: "browser\\.open\\(\\s*\\{(?![^}]*\\b(?:app|target)\\s*:)"
scope: tool
interruptMode: tool-only
repeatMode: once
---
browser relay が有効なため、`app` を指定しない `browser.open` は利用者自身の Chrome（利用者の login と tab）を操作する。local の画面確認や調査は `app: "auto"` を渡し、使い捨ての browser で行う。利用者の login が要る操作のときだけ、利用者の Chrome をそのまま使う。
