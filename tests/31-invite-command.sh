#!/usr/bin/env sh
# Команда /invite (стабы). Часть проверок: sh test.sh [фильтр] или sh tests/31-invite-command.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "команда /invite (стабы)"
newsb
mkdir -p "$SB/work" "$SB/cfg/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2]}\n' > "$SB/cfg/tg-bridge/config.json"
cat > "$SB/tg-stub" <<'STUB'
#!/bin/sh
printf 'ARGS: %s\n' "$*" >> "$STUB_OUT"
cat >> "$STUB_OUT"
printf '\n---\n' >> "$STUB_OUT"
echo "Код приглашения: TESTCODE"
STUB
cat > "$SB/pi-stub" <<'STUB'
#!/bin/sh
echo "ответ стаба"
STUB
chmod +x "$SB/tg-stub" "$SB/pi-stub"
run_inv() {
  printf '%s' "$2" | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
    TG_PI_MODEL="stub/model" TG_CHAT_ID="$1" STUB_OUT="$SB/out" python3 examples/pi-bridge.py
}
: > "$SB/out"
run_inv '' "/invite"
grep -q "ARGS: invite$" "$SB/out"
grep -q "Код приглашения: TESTCODE" "$SB/out"
run_inv '' "/invite 48"
grep -q "ARGS: invite --ttl 48" "$SB/out"
run_inv '' "/invite list"
grep -q "ARGS: invite list" "$SB/out"
run_inv '' "/invite revoke ABCD2345"
grep -q "ARGS: invite revoke ABCD2345" "$SB/out"
: > "$SB/out"
run_inv '' "/invite revoke"
grep -q "Использование: /invite" "$SB/out"
run_inv '' "/invite чепуха"
grep -q "Использование: /invite" "$SB/out"
run_inv 2 "/invite"
grep -q "только владельцу" "$SB/out"
if grep -q "ARGS: invite" "$SB/out"; then
  echo "test: /invite семьи не должен вызывать tg invite" >&2; exit 1
fi
run_inv 1 "/invite"
grep -q "ARGS: invite$" "$SB/out"
rm -rf "$SB"
