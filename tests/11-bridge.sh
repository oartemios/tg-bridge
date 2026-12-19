#!/usr/bin/env sh
# Команды и фоновые задачи pi-моста (стабы, без LLM). Часть проверок: sh test.sh [фильтр] или sh tests/11-bridge.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "команды и фоновые задачи pi-моста (стабы, без LLM)"
newsb
mkdir -p "$SB/work"
cat > "$SB/tg-stub" <<'STUB'
#!/bin/sh
cat >> "$STUB_OUT"
printf '\n---\n' >> "$STUB_OUT"
STUB
cat > "$SB/pi-stub" <<'STUB'
#!/bin/sh
echo "ответ стаба"
STUB
chmod +x "$SB/tg-stub" "$SB/pi-stub"
run_bridge() {
  printf '%s' "$1" | STUB_OUT="$SB/out" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" TG_PI_MODEL="stub/model" python3 examples/pi-bridge.py
}
run_bridge "/help"
grep -q "Команды:" "$SB/out"
run_bridge "/think medium"
grep -q "medium" "$SB/work/bridge-state.json"
run_bridge "/new"
grep -q "session" "$SB/work/bridge-state.json"
run_bridge "привет"
grep -q "ответ стаба" "$SB/out"
run_bridge "/task долгая работа"
grep -q "Задача #1 принята" "$SB/out"
# фоновая задача со стабом завершается почти сразу; ждём уведомление
i=0
while [ "$i" -lt 20 ]; do
  grep -q "Задача #1 готова" "$SB/out" && break
  sleep 0.2; i=$((i+1))
done
grep -q "Задача #1 готова" "$SB/out"
grep -q "done" "$SB/work/tasks/1.json"
run_bridge "/tasks"
grep -q "#1" "$SB/out"
run_bridge "/чепуха"
grep -q "Неизвестная команда" "$SB/out"
rm -rf "$SB"
