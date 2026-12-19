#!/usr/bin/env sh
# Песочница: read-only инструменты семьи (стабы). Часть проверок: sh test.sh [фильтр] или sh tests/22-sandbox.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "песочница: read-only инструменты семьи (стабы)"
newsb
mkdir -p "$SB/work" "$SB/cfg/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2]}\n' > "$SB/cfg/tg-bridge/config.json"
cat > "$SB/pi-stub" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$STUB_ARGS"
echo "ответ стаба"
STUB
cat > "$SB/tg-stub" <<'STUB'
#!/bin/sh
cat >> "$STUB_OUT"
printf '\n---\n' >> "$STUB_OUT"
STUB
cat > "$SB/check_args.py" <<'PYEOF'
import sys
args = open(sys.argv[1]).read().splitlines()
assert args, "pi не вызван"
want = sys.argv[2]
if want == "-":
    assert "--tools" not in args, "--tools не ожидался: %s" % args
else:
    assert args.count("--tools") == 1, args
    i = args.index("--tools")
    assert args[i + 1] == want, (args[i + 1], want, args)
PYEOF
chmod +x "$SB/pi-stub" "$SB/tg-stub"
# $1=TG_CHAT_ID $2=текст $3=TG_PI_FAMILY_TOOLS ("-" — не выставлять, "" — пустое) $4=out $5=args $6=work
run_sb() {
  if [ "$3" = "-" ]; then
    printf '%s' "$2" | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$6" TG_BIN="$SB/tg-stub" \
      TG_PI_BIN="$SB/pi-stub" TG_PI_MODEL="stub/model" TG_CHAT_ID="$1" STUB_OUT="$4" \
      STUB_ARGS="$5" python3 examples/pi-bridge.py
  else
    printf '%s' "$2" | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$6" TG_BIN="$SB/tg-stub" \
      TG_PI_BIN="$SB/pi-stub" TG_PI_MODEL="stub/model" TG_CHAT_ID="$1" STUB_OUT="$4" \
      STUB_ARGS="$5" TG_PI_FAMILY_TOOLS="$3" python3 examples/pi-bridge.py
  fi
}
# семья по умолчанию: --tools read,grep,find,ls (значение сразу после флага)
run_sb 2 "привет" - "$SB/out" "$SB/args" "$SB/work"
grep -q "ответ стаба" "$SB/out"
python3 "$SB/check_args.py" "$SB/args" "read,grep,find,ls"
# владелец (TG_CHAT_ID пуст или равен chat_id владельца) — флага --tools нет
run_sb "" "привет" - "$SB/out" "$SB/args" "$SB/work"
python3 "$SB/check_args.py" "$SB/args" -
run_sb 1 "привет" - "$SB/out" "$SB/args" "$SB/work"
python3 "$SB/check_args.py" "$SB/args" -
# TG_PI_FAMILY_TOOLS переопределяет набор; пустое значение = полные (осознанный opt-out)
run_sb 2 "привет" "read,ls" "$SB/out" "$SB/args" "$SB/work"
python3 "$SB/check_args.py" "$SB/args" "read,ls"
run_sb 2 "привет" "" "$SB/out" "$SB/args" "$SB/work"
python3 "$SB/check_args.py" "$SB/args" -
# /max семьи тоже с --tools
: > "$SB/out"
run_sb 2 "/max вопрос флагману" - "$SB/out" "$SB/args" "$SB/work"
grep -q "ответ стаба" "$SB/out"
python3 "$SB/check_args.py" "$SB/args" "read,grep,find,ls"
# фоновая задача семьи: в task json есть tools, pi фоновой задачи вызван с --tools
: > "$SB/out-task"
run_sb 2 "/task семейная задача" - "$SB/out-task" "$SB/args-task" "$SB/work"
grep -q "Задача #1 принята" "$SB/out-task"
i=0
while [ "$i" -lt 20 ]; do
  grep -q "Задача #1 готова" "$SB/out-task" && break
  sleep 0.2; i=$((i+1))
done
grep -q "Задача #1 готова" "$SB/out-task"
grep -q '"tools": "read,grep,find,ls"' "$SB/work/tasks/1.json"
python3 "$SB/check_args.py" "$SB/args-task" "read,grep,find,ls"
# фоновая задача владельца: tools=null, pi без --tools
: > "$SB/out-owner-task"
run_sb "" "/task задача владельца" - "$SB/out-owner-task" "$SB/args-owner-task" "$SB/work"
grep -q "Задача #2 принята" "$SB/out-owner-task"
i=0
while [ "$i" -lt 20 ]; do
  grep -q "Задача #2 готова" "$SB/out-owner-task" && break
  sleep 0.2; i=$((i+1))
done
grep -q "Задача #2 готова" "$SB/out-owner-task"
grep -q '"tools": null' "$SB/work/tasks/2.json"
python3 "$SB/check_args.py" "$SB/args-owner-task" -
# совместимость: старая задача без поля tools — без флага
printf '{"id": 3, "text": "старая задача", "status": "running", "started": 1, "model": "stub/model", "pid": null, "chat": null}\n' > "$SB/work/tasks/3.json"
XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID='' STUB_OUT="$SB/out-old" STUB_ARGS="$SB/args-old" \
  python3 examples/pi-bridge.py --run-task 3 </dev/null
grep -q '"status": "done"' "$SB/work/tasks/3.json"
python3 "$SB/check_args.py" "$SB/args-old" -
# /status: семья видит свои инструменты, владелец — полные
: > "$SB/out"
run_sb 2 "/status" - "$SB/out" "$SB/args" "$SB/work"
grep -q "Инструменты: read,grep,find,ls" "$SB/out"
: > "$SB/out"
run_sb "" "/status" - "$SB/out" "$SB/args" "$SB/work"
grep -q "Инструменты: полные" "$SB/out"
rm -rf "$SB"
