#!/usr/bin/env sh
# Хук доставки deliver_cmd. Часть проверок: sh test.sh [фильтр] или sh tests/10-deliver.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "хук доставки (deliver_cmd)"
newsb
mkdir -p "$SB/tg-bridge"
HOOK="$SB/hook.sh"
printf '#!/bin/sh\ncat > "%s/got.txt"\n' "$SB" > "$HOOK"
chmod +x "$HOOK"
printf '{"token":"x","chat_id":1,"deliver_cmd":"%s"}\n' "$HOOK" > "$SB/tg-bridge/config.json"
# успешная доставка: текст сообщения должен прийти в stdin хука
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import sys
import tests.tgload
m = tests.tgload.load()
assert m._deliver("привет из теста") is True
assert open(sys.argv[1] + "/got.txt").read() == "привет из теста"
PYEOF
# отказ хука: доставка не удалась (watcher оставит сообщение в очереди)
printf '{"token":"x","chat_id":1,"deliver_cmd":"exit 3"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - <<'PYEOF'

import tests.tgload
m = tests.tgload.load()
assert m._deliver("ещё раз") is False
PYEOF
# без хука и без Herdr запуск watcher обязан отказывать (прежнее поведение)
printf '{"token":"x","chat_id":1}\n' > "$SB/tg-bridge/config.json"
if XDG_CONFIG_HOME="$SB" HC_TERMINAL_ID='' python3 bin/tg watch start >/dev/null 2>&1; then
  echo "test: watch start без Herdr и без deliver_cmd должен отказывать" >&2; exit 1
fi
rm -rf "$SB"
