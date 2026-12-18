#!/usr/bin/env sh
# Проверки канала: синтаксис, версия, сборка архива, установка из архива в песочный HOME.
# Локально: sh test.sh. В CI запускается на Linux и macOS (.github/workflows/ci.yml).
set -eu
cd "$(dirname "$0")"
say() { printf '\n== %s\n' "$*"; }

say "синтаксис"
python3 -m py_compile bin/tg examples/pi-bridge.py examples/stt-openai.py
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

say "голосовые (stt_cmd, стабы)"
SB="$(mktemp -d)"
mkdir -p "$SB/tg-bridge"
# успешный хук: байты из stdin, env TG_VOICE_FILE и TG_VOICE_DURATION, текст в stdout
HOOK="$SB/stt-ok.sh"
cat > "$HOOK" <<STUB
#!/bin/sh
cat > "$SB/got.ogg"
cp "\$TG_VOICE_FILE" "$SB/env.ogg"
printf '%s' "\$TG_VOICE_FILE" > "$SB/envpath.txt"
printf '%s' "\$TG_VOICE_DURATION" > "$SB/dur.txt"
echo "распознанный текст"
STUB
chmod +x "$HOOK"
printf '{"token":"x","chat_id":1,"stt_cmd":"%s"}\n' "$HOOK" > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
SB = sys.argv[1]
urls = []
class Resp:
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def read(self): return b"ogg-bytes-123"
def fake_urlopen(url, *a, **kw):
    urls.append(url)
    return Resp()
def fake_api(method, **params):
    assert method == "getFile" and params.get("file_id") == "f1", (method, params)
    return {"file_path": "voice/f.oga"}
m.api = fake_api
m.urllib.request.urlopen = fake_urlopen
out = m.msg_text({"message_id": 1, "voice": {"file_id": "f1", "duration": 7}}, [])
assert out == "(голосовое, 7 сек): распознанный текст", out
assert open(SB + "/got.ogg", "rb").read() == b"ogg-bytes-123"
assert open(SB + "/env.ogg", "rb").read() == b"ogg-bytes-123"
assert open(SB + "/dur.txt").read() == "7"
assert urls[0] == "https://api.telegram.org/file/botx/voice/f.oga", urls
vpath = open(SB + "/envpath.txt").read()
assert vpath.endswith(".ogg"), vpath
assert not os.path.exists(vpath), "временный файл хука не удалён: " + vpath
out = m.msg_text({"message_id": 2, "audio": {"file_id": "f1", "duration": 3}}, [])
assert out == "(аудио, 3 сек): распознанный текст", out
PYEOF
# текстовое сообщение и цитата reply не трогают stt и сеть
HOOK2="$SB/stt-called.sh"
printf '#!/bin/sh\ntouch "%s/called"\necho "не должно вызываться"\n' "$SB" > "$HOOK2"
chmod +x "$HOOK2"
printf '{"token":"x","chat_id":1,"stt_cmd":"%s"}\n' "$HOOK2" > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
SB = sys.argv[1]
def no_net(*a, **kw):
    raise AssertionError("stt не должен обращаться к сети для текста")
m.api = no_net
m.urllib.request.urlopen = no_net
assert m.msg_text({"message_id": 3, "text": "привет"}, []) == "привет"
out = m.msg_text({"message_id": 4, "text": "ответ", "reply_to_message": {"message_id": 5, "text": "вопрос"}}, [])
assert out == "(в ответ на: «вопрос») ответ", out
assert not os.path.exists(SB + "/called"), "stt-хук вызван для текстового сообщения"
PYEOF
# ненулевой rc хука → пометка «не распознано»
printf '{"token":"x","chat_id":1,"stt_cmd":"exit 2"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
class Resp:
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def read(self): return b"ogg-bytes-123"
m.api = lambda method, **params: {"file_path": "voice/f.oga"}
m.urllib.request.urlopen = lambda *a, **kw: Resp()
out = m.msg_text({"message_id": 6, "voice": {"file_id": "f1", "duration": 5}}, [])
assert out == "<голосовое, 5 сек: не распознано>", out
PYEOF
# без stt_cmd → пометка «stt_cmd не настроен», сеть не дёргается
printf '{"token":"x","chat_id":1}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
def no_net(*a, **kw):
    raise AssertionError("без stt_cmd сеть не нужна")
m.api = no_net
m.urllib.request.urlopen = no_net
out = m.msg_text({"message_id": 7, "voice": {"file_id": "f1", "duration": 4}}, [])
assert out == "<голосовое, 4 сек: stt_cmd не настроен>", out
PYEOF
rm -rf "$SB"

say "мастер setup: голосовые (--stt/--stt-key, стабы)"
SB="$(mktemp -d)"
SHARE="$SB/home/.local/share/tg-bridge"
mkdir -p "$SHARE/examples" "$SB/cfg"
# стаб вместо stt-openai.py: печатает значение OPENAI_API_KEY, которое экспортирует stt_cmd
cat > "$SHARE/examples/stt-openai.py" <<'STUB'
import os
print(os.environ.get("OPENAI_API_KEY", ""), end="")
STUB
chmod +x "$SHARE/examples/stt-openai.py"
# чекер: подменяет api стабом и вызывает setup с --stt-key; ключ передаётся аргументом
cat > "$SB/check_setup.py" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, os, stat, subprocess, sys
key = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
calls = []
def fake_api(method, **params):
    calls.append((method, params))
    if method == "getMe": return {"username": "stubbot", "first_name": "Stub"}
    if method == "sendMessage": return {"message_id": 1}
    raise AssertionError(method)
m.api = fake_api
out = io.StringIO()
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
    m.setup(["--token", "x", "--chat-id", "1", "--stt-key", key])
assert key not in out.getvalue(), "ключ напечатан в выводе мастера"
cfg_path, env_path = m.CFG_DIR / "config.json", m.CFG_DIR / "stt.env"
assert stat.S_IMODE(cfg_path.stat().st_mode) == 0o600, oct(cfg_path.stat().st_mode)
assert stat.S_IMODE(env_path.stat().st_mode) == 0o600, oct(env_path.stat().st_mode)
cfg = json.loads(cfg_path.read_text())
assert cfg["token"] == "x" and cfg["chat_id"] == 1, cfg
assert cfg.get("deliver_cmd") == "echo hi", "прежние поля конфига не сохранились"
cmd = cfg.get("stt_cmd") or ""
assert str(env_path) in cmd and "stt-openai.py" in cmd, cmd
exp = os.environ.get("EXPECT_EXAMPLE")
if exp: assert exp in cmd, (exp, cmd)
assert env_path.read_text().startswith("export OPENAI_API_KEY="), env_path.read_text()
assert any(c[0] == "sendMessage" for c in calls), calls
# stt_cmd целиком в sh: stt.env экспортирует ключ, стаб печатает $OPENAI_API_KEY
r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
assert r.returncode == 0 and r.stdout == key, (r.returncode, r.stdout, r.stderr)
# префикс stt_cmd до `;` сам по себе экспортирует ключ
prefix = cmd.split(";")[0]
r = subprocess.run(["sh", "-c", prefix + '; printf "%s" "$OPENAI_API_KEY"'], capture_output=True, text=True)
assert r.returncode == 0 and r.stdout == key, (r.returncode, r.stdout, r.stderr)
PYEOF
# 1) --stt-key: stt_cmd и прежние поля в config.json (600), stt.env (600), ключ реально экспортируется
C1="$SB/cfg1"; mkdir -p "$C1/tg-bridge"
printf '{"token":"old","chat_id":9,"deliver_cmd":"echo hi"}\n' > "$C1/tg-bridge/config.json"
XDG_CONFIG_HOME="$C1" HOME="$SB/home" TG_BRIDGE_HOME="$SHARE" HC_TERMINAL_ID='' OPENAI_API_KEY='' \
  EXPECT_EXAMPLE="$SHARE/examples/stt-openai.py" python3 "$SB/check_setup.py" "sk-test" </dev/null
# 2) ключ с одинарной кавычкой (и пробелом) — sh-кавычки выдерживают
C2="$SB/cfg2"; mkdir -p "$C2/tg-bridge"
printf '{"token":"old","chat_id":9,"deliver_cmd":"echo hi"}\n' > "$C2/tg-bridge/config.json"
XDG_CONFIG_HOME="$C2" HOME="$SB/home" TG_BRIDGE_HOME="$SHARE" HC_TERMINAL_ID='' OPENAI_API_KEY='' \
  EXPECT_EXAMPLE="$SHARE/examples/stt-openai.py" python3 "$SB/check_setup.py" "sk-'quote' it's" </dev/null
# 3) без TG_BRIDGE_HOME пример ищется в ~/.local/share/tg-bridge (песочный HOME)
C3="$SB/cfg3"; mkdir -p "$C3/tg-bridge"
printf '{"token":"old","chat_id":9,"deliver_cmd":"echo hi"}\n' > "$C3/tg-bridge/config.json"
XDG_CONFIG_HOME="$C3" HOME="$SB/home" HC_TERMINAL_ID='' OPENAI_API_KEY='' \
  EXPECT_EXAMPLE="$SHARE/examples/stt-openai.py" python3 "$SB/check_setup.py" "sk-home" </dev/null
# 4) --stt без ключа в окружении → ошибка, конфиг не тронут, stt.env не создан
C4="$SB/cfg4"; mkdir -p "$C4/tg-bridge"
printf '{"token":"old","chat_id":9}\n' > "$C4/tg-bridge/config.json"
XDG_CONFIG_HOME="$C4" HOME="$SB/home" TG_BRIDGE_HOME="$SHARE" HC_TERMINAL_ID='' OPENAI_API_KEY='' python3 - <<'PYEOF'
import importlib.machinery, importlib.util, json
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
def no_net(*a, **kw):
    raise AssertionError("без ключа мастер не должен обращаться к API")
m.api = no_net
try:
    m.setup(["--token", "x", "--chat-id", "1", "--stt"])
except SystemExit as e:
    assert "OPENAI_API_KEY" in str(e), str(e)
else:
    raise AssertionError("--stt без OPENAI_API_KEY должен завершаться ошибкой")
cfg = json.loads((m.CFG_DIR / "config.json").read_text())
assert "stt_cmd" not in cfg and cfg["token"] == "old", cfg
assert not (m.CFG_DIR / "stt.env").exists()
PYEOF
# 5) --stt с OPENAI_API_KEY из окружения → stt_cmd включает ключ из окружения
C5="$SB/cfg5"; mkdir -p "$C5/tg-bridge"
XDG_CONFIG_HOME="$C5" HOME="$SB/home" TG_BRIDGE_HOME="$SHARE" HC_TERMINAL_ID='' OPENAI_API_KEY="sk-env-key" python3 - <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, stat, subprocess
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
def fake_api(method, **params):
    if method == "getMe": return {"username": "stubbot", "first_name": "Stub"}
    if method == "sendMessage": return {"message_id": 1}
    raise AssertionError(method)
m.api = fake_api
out = io.StringIO()
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
    m.setup(["--token", "x", "--chat-id", "1", "--stt"])
assert "sk-env-key" not in out.getvalue()
env_path = m.CFG_DIR / "stt.env"
assert env_path.exists() and stat.S_IMODE(env_path.stat().st_mode) == 0o600
cmd = json.loads((m.CFG_DIR / "config.json").read_text())["stt_cmd"]
r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
assert r.returncode == 0 and r.stdout == "sk-env-key", (r.returncode, r.stdout, r.stderr)
PYEOF
# 6) без флагов и не-tty: вопрос не задаётся, stt_cmd и stt.env не появляются, не виснет
C6="$SB/cfg6"; mkdir -p "$C6/tg-bridge"
XDG_CONFIG_HOME="$C6" HOME="$SB/home" TG_BRIDGE_HOME="$SHARE" HC_TERMINAL_ID='' OPENAI_API_KEY='sk-env-key' \
  python3 - <<'PYEOF'
import importlib.machinery, importlib.util, json, sys
assert not sys.stdin.isatty()
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
def fake_api(method, **params):
    if method == "getMe": return {"username": "stubbot", "first_name": "Stub"}
    if method == "sendMessage": return {"message_id": 1}
    raise AssertionError(method)
m.api = fake_api
m.setup(["--token", "x", "--chat-id", "1"])
cfg = json.loads((m.CFG_DIR / "config.json").read_text())
assert "stt_cmd" not in cfg, cfg
assert not (m.CFG_DIR / "stt.env").exists()
PYEOF
# 7) пример stt-openai.py не найден нигде → предупреждение, голосовые не включаются
C7="$SB/cfg7"; mkdir -p "$C7/tg-bridge" "$SB/norepo/bin"
cp bin/tg "$SB/norepo/bin/tg"
XDG_CONFIG_HOME="$C7" HOME="$SB/home-empty" TG_BRIDGE_HOME="$SB/share-empty" HC_TERMINAL_ID='' OPENAI_API_KEY='' \
  python3 - "$SB/norepo/bin/tg" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, sys
script = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("tg", script)
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
def fake_api(method, **params):
    if method == "getMe": return {"username": "stubbot", "first_name": "Stub"}
    if method == "sendMessage": return {"message_id": 1}
    raise AssertionError(method)
m.api = fake_api
out = io.StringIO()
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
    m.setup(["--token", "x", "--chat-id", "1", "--stt-key", "sk-test"])
cfg = json.loads((m.CFG_DIR / "config.json").read_text())
assert "stt_cmd" not in cfg, cfg
assert not (m.CFG_DIR / "stt.env").exists()
assert "stt-openai.py" in out.getvalue() and "sk-test" not in out.getvalue(), out.getvalue()
PYEOF
rm -rf "$SB"

say "OK"
