#!/usr/bin/env sh
# Проверки канала: синтаксис, версия, сборка архива, установка из архива в песочный HOME.
# Локально: sh test.sh. В CI запускается на Linux и macOS (.github/workflows/ci.yml).
set -eu
cd "$(dirname "$0")"
say() { printf '\n== %s\n' "$*"; }

say "синтаксис"
python3 -m py_compile bin/tg examples/pi-bridge.py
for f in install.sh build.sh test.sh; do sh -n "$f"; done

say "версия"
V="$(sed -n 's/^VERSION = "\([^"]*\)".*/\1/p' bin/tg)"
[ -n "$V" ] || { echo "test: нет VERSION в bin/tg" >&2; exit 1; }
OUT="$(python3 bin/tg version)"
[ "$OUT" = "tg-bridge $V" ] || { echo "test: tg version → '$OUT', ожидал 'tg-bridge $V'" >&2; exit 1; }
python3 bin/tg --version >/dev/null
# версия обязана работать даже при битом конфиге
SB="$(mktemp -d)"; mkdir -p "$SB/tg-bridge"; printf '{broken' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 bin/tg version >/dev/null
rm -rf "$SB"

say "сборка архива"
sh build.sh
NAME="tg-bridge-$V"
if command -v shasum >/dev/null 2>&1; then (cd dist && shasum -a 256 -c "$NAME.tar.gz.sha256")
else (cd dist && sha256sum -c "$NAME.tar.gz.sha256"); fi
# состав архива == отслеживаемые git файлы
LIST="$(mktemp)"
git -c core.quotepath=false ls-files | sed "s|^|$NAME/|" | sort > "$LIST"
tar -tzf "dist/$NAME.tar.gz" | grep -v '/$' | sort | diff "$LIST" -
rm -f "$LIST"
T="$(mktemp -d)"
tar -xzf "dist/$NAME.tar.gz" -C "$T"
# отдельными командами: цепочка && под set -e не роняет скрипт
[ -x "$T/$NAME/bin/tg" ]
[ -x "$T/$NAME/install.sh" ]
[ -x "$T/$NAME/build.sh" ]

say "установка из архива в песочный HOME"
SB="$(mktemp -d)"
(cd "$T/$NAME" && HOME="$SB" sh install.sh)
[ -x "$SB/.local/bin/tg" ]
[ "$("$SB/.local/bin/tg" version)" = "tg-bridge $V" ]
[ -f "$SB/.config/tg-bridge/config.example.json" ]
rm -rf "$T" "$SB"
say "хук доставки (deliver_cmd)"
SB="$(mktemp -d)"
mkdir -p "$SB/tg-bridge"
HOOK="$SB/hook.sh"
printf '#!/bin/sh\ncat > "%s/got.txt"\n' "$SB" > "$HOOK"
chmod +x "$HOOK"
printf '{"token":"x","chat_id":1,"deliver_cmd":"%s"}\n' "$HOOK" > "$SB/tg-bridge/config.json"
# успешная доставка: текст сообщения должен прийти в stdin хука
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
assert m._deliver("привет из теста") is True
assert open(sys.argv[1] + "/got.txt").read() == "привет из теста"
PYEOF
# отказ хука: доставка не удалась (watcher оставит сообщение в очереди)
printf '{"token":"x","chat_id":1,"deliver_cmd":"exit 3"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - <<'PYEOF'
import importlib.machinery, importlib.util
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
assert m._deliver("ещё раз") is False
PYEOF
# без хука и без Herdr запуск watcher обязан отказывать (прежнее поведение)
printf '{"token":"x","chat_id":1}\n' > "$SB/tg-bridge/config.json"
if XDG_CONFIG_HOME="$SB" HC_TERMINAL_ID='' python3 bin/tg watch start >/dev/null 2>&1; then
  echo "test: watch start без Herdr и без deliver_cmd должен отказывать" >&2; exit 1
fi
rm -rf "$SB"

say "команды и фоновые задачи pi-моста (стабы, без LLM)"
SB="$(mktemp -d)"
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

say "OK"
