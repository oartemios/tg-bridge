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

say "семейный доступ и ретраи (bin/tg)"
SB="$(mktemp -d)"
mkdir -p "$SB/tg-bridge"
HOOK="$SB/hook.sh"
cat > "$HOOK" <<STUB
#!/bin/sh
cat > "$SB/got.txt"
printf '%s' "\$TG_CHAT_ID" > "$SB/chat.txt"
STUB
chmod +x "$HOOK"
printf '{"token":"x","chat_id":1,"allowed_chats":[2,3],"deliver_cmd":"%s"}\n' "$HOOK" > "$SB/tg-bridge/config.json"
# _chat_allowed и TG_CHAT_ID в env хука доставки
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
SB = sys.argv[1]
assert m._chat_allowed(1) is True
assert m._chat_allowed(2) is True and m._chat_allowed(3) is True
assert m._chat_allowed(99) is False and m._chat_allowed(None) is False
assert m._deliver("семейное сообщение", 2) is True
assert open(SB + "/got.txt").read() == "семейное сообщение"
assert open(SB + "/chat.txt").read() == "2", open(SB + "/chat.txt").read()
assert m._deliver("от владельца") is True
assert open(SB + "/chat.txt").read() == "1", open(SB + "/chat.txt").read()
PYEOF
# pending: старый str-формат = владелец; watch_loop берёт разрешённые чаты, семья в очередь dict
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import importlib.machinery, importlib.util, json, sys
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
SB = sys.argv[1]
items = m._pending_items(["старое", {"chat": 2, "text": "новое"}])
assert items == [{"chat": 1, "text": "старое"}, {"chat": 2, "text": "новое"}], items
m.STATE.write_text(json.dumps({"offset": 0, "pending": ["из старой очереди"]}))
delivered = []
def fake_deliver(text, chat_id=None):
    delivered.append((chat_id, text))
    return chat_id != 2
m._deliver = fake_deliver
calls = []
def fake_api(method, **params):
    calls.append(method)
    if method == "getUpdates":
        if calls.count("getUpdates") == 1:
            return [
                {"update_id": 10, "message": {"message_id": 1, "chat": {"id": 1}, "text": "владелец"}},
                {"update_id": 11, "message": {"message_id": 2, "chat": {"id": 2}, "text": "семья"}},
                {"update_id": 12, "message": {"message_id": 3, "chat": {"id": 9}, "text": "чужой"}},
            ]
        raise SystemExit
    if method == "sendMessage":
        return {"message_id": 1}
    raise AssertionError(method)
m.api = fake_api
try:
    m.watch_loop()
except SystemExit:
    pass
assert delivered == [(1, "из старой очереди"), (1, "владелец"), (2, "семья"), (2, "семья")], delivered
st = json.loads(m.STATE.read_text())
assert st["offset"] == 12, st
assert st["pending"] == [{"chat": 2, "text": "семья"}], st
PYEOF
# без хука семейные сообщения отбрасываются (в очередь не кладутся), владелец — прежний путь Herdr
printf '{"token":"x","chat_id":1,"allowed_chats":[2]}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
out = io.StringIO()
with contextlib.redirect_stdout(out):
    ok = m._deliver("семейное без хука", 2)
assert ok is True, ok
assert "семейные чаты требуют deliver_cmd" in out.getvalue(), out.getvalue()
PYEOF
# tg send --chat-id: посторонний чат — ошибка до сети, разрешённый — api с его chat_id, текст без флага
XDG_CONFIG_HOME="$SB" python3 - <<'PYEOF'
import importlib.machinery, importlib.util
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
calls = []
def fake_api(method, **params):
    calls.append((method, params))
    return {"message_id": 42}
m.api = fake_api
try:
    m.send(["--chat-id", "9", "привет"])
except SystemExit as e:
    assert "не разрешён" in str(e), str(e)
else:
    raise AssertionError("send в посторонний чат должен отказывать")
assert calls == [], calls
m.send(["--chat-id", "2", "привет", "семье"])
assert len(calls) == 1, calls
method, params = calls[0]
assert method == "sendMessage" and params["chat_id"] == 2, params
assert params["text"] == "привет семье", params
calls.clear()
m.send(["владельцу"])
assert calls[0][1]["chat_id"] == 1, calls
PYEOF
# api 429: retry_after из тела, повтор; fallback 5 с и максимум 3 повтора
XDG_CONFIG_HOME="$SB" python3 - <<'PYEOF'
import importlib.machinery, importlib.util, io, urllib.error
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
class Resp:
    def __init__(self, payload): self.payload = payload
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def read(self): return self.payload
calls, sleeps = [], []
def fake_urlopen(url, *a, **kw):
    calls.append(url)
    if len(calls) == 1:
        raise urllib.error.HTTPError(url, 429, "Too Many Requests", {},
                                     io.BytesIO(b'{"ok":false,"parameters":{"retry_after":0}}'))
    return Resp(b'{"ok":true,"result":{"message_id":5}}')
m.urllib.request.urlopen = fake_urlopen
m.time.sleep = sleeps.append
assert m.api("sendMessage", chat_id=1, text="hi") == {"message_id": 5}
assert len(calls) == 2 and sleeps == [0], (calls, sleeps)
calls.clear(); sleeps.clear()
def always_429(url, *a, **kw):
    calls.append(url)
    raise urllib.error.HTTPError(url, 429, "Too Many Requests", {}, io.BytesIO(b'{"ok":false}'))
m.urllib.request.urlopen = always_429
try:
    m.api("sendMessage", chat_id=1, text="hi")
except urllib.error.HTTPError as e:
    assert e.code == 429
else:
    raise AssertionError("429 после 3 повторов должен пробрасывать ошибку")
assert len(calls) == 4, len(calls)
assert sleeps == [5, 5, 5], sleeps
PYEOF
rm -rf "$SB"

say "семейный доступ и ретраи (pi-bridge, стабы)"
SB="$(mktemp -d)"
mkdir -p "$SB/work" "$SB/work-owner" "$SB/work-owner-id" "$SB/cfg/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2]}\n' > "$SB/cfg/tg-bridge/config.json"
cat > "$SB/pi-stub" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" > "$STUB_ARGS"
pwd > "$STUB_CWD"
echo "ответ стаба"
STUB
cat > "$SB/tg-stub" <<'STUB'
#!/bin/sh
{
  printf 'ARGS: %s\n' "$*"
  cat
  printf '\n---\n'
} >> "$STUB_OUT"
STUB
chmod +x "$SB/pi-stub" "$SB/tg-stub"
# семья (TG_CHAT_ID=2): своя сессия uuid5, свой каталог chats/2, ответ через --chat-id 2
printf 'привет от семьи' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID=2 STUB_OUT="$SB/out-family" STUB_ARGS="$SB/args-family" STUB_CWD="$SB/cwd-family" \
  python3 examples/pi-bridge.py
grep -q "ARGS: send --chat-id 2 -" "$SB/out-family"
grep -q "ответ стаба" "$SB/out-family"
[ "$(cat "$SB/cwd-family")" = "$(cd "$SB/work/chats/2" && pwd -P)" ]
python3 - "$SB/args-family" <<'PYEOF'
import sys, uuid
args = open(sys.argv[1]).read().splitlines()
assert "[tg от члена семьи] привет от семьи" in args, args
sid = args[args.index("--session-id") + 1]
exp = str(uuid.uuid5(uuid.NAMESPACE_URL, "tg-bridge/pi-chat-2"))
assert sid == exp, (sid, exp)
PYEOF
# /think и /new семьи пишут только в st["chats"]["2"], top-level не трогают
printf '/think medium' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID=2 STUB_OUT="$SB/out-family-think" STUB_ARGS="$SB/args-family" STUB_CWD="$SB/cwd-family" \
  python3 examples/pi-bridge.py
python3 - "$SB/work/bridge-state.json" <<'PYEOF'
import json, sys
st = json.load(open(sys.argv[1]))
assert st["chats"]["2"]["think"] == "medium", st
assert "think" not in st and "session" not in st, st
PYEOF
printf '/new' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID=2 STUB_OUT="$SB/out-family-new" STUB_ARGS="$SB/args-family" STUB_CWD="$SB/cwd-family" \
  python3 examples/pi-bridge.py
python3 - "$SB/work/bridge-state.json" <<'PYEOF'
import json, sys
st = json.load(open(sys.argv[1]))
assert st["chats"]["2"]["session"], st
assert st["chats"]["2"]["think"] == "medium", st
assert "session" not in st, st
PYEOF
# фоновая задача семьи: поле chat=2, результат уходит с --chat-id 2
printf '/task семейная задача' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID=2 STUB_OUT="$SB/out-family-task" STUB_ARGS="$SB/args-task" STUB_CWD="$SB/cwd-task" \
  python3 examples/pi-bridge.py
grep -q "Задача #1 принята" "$SB/out-family-task"
i=0
while [ "$i" -lt 20 ]; do
  grep -q "Задача #1 готова" "$SB/out-family-task" && break
  sleep 0.2; i=$((i+1))
done
grep -q "Задача #1 готова" "$SB/out-family-task"
grep -q "ARGS: send --chat-id 2 -" "$SB/out-family-task"
grep -q '"chat": "2"' "$SB/work/tasks/1.json"
# задача владельца в том же TG_PI_DIR: chat=null
printf '/task задача владельца' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID='' STUB_OUT="$SB/out-owner-task" STUB_ARGS="$SB/args-owner-task" STUB_CWD="$SB/cwd-owner-task" \
  python3 examples/pi-bridge.py
grep -q "Задача #2 принята" "$SB/out-owner-task"
i=0
while [ "$i" -lt 20 ]; do
  grep -q "Задача #2 готова" "$SB/out-owner-task" && break
  sleep 0.2; i=$((i+1))
done
grep -q "Задача #2 готова" "$SB/out-owner-task"
grep -q '"chat": null' "$SB/work/tasks/2.json"
# /tasks: семья видит только свои, владелец — все с пометкой чата
printf '/tasks' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID=2 STUB_OUT="$SB/out-tasks-family" STUB_ARGS="$SB/args-task" STUB_CWD="$SB/cwd-task" \
  python3 examples/pi-bridge.py
grep -q "#1" "$SB/out-tasks-family"
if grep -q "#2" "$SB/out-tasks-family"; then
  echo "test: семья видит чужую задачу в /tasks" >&2; exit 1
fi
printf '/tasks' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work" TG_BIN="$SB/tg-stub" TG_PI_BIN="$SB/pi-stub" \
  TG_PI_MODEL="stub/model" TG_CHAT_ID='' STUB_OUT="$SB/out-tasks-owner" STUB_ARGS="$SB/args-owner-task" STUB_CWD="$SB/cwd-owner-task" \
  python3 examples/pi-bridge.py
grep -q "#1" "$SB/out-tasks-owner" && grep -q "чат 2" "$SB/out-tasks-owner"
grep -q "#2" "$SB/out-tasks-owner" && grep -q "чат владелец" "$SB/out-tasks-owner"
# владелец без TG_CHAT_ID: прежний каталог WORKDIR, прежняя сессия, без --chat-id
printf 'привет от владельца' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work-owner" TG_BIN="$SB/tg-stub" \
  TG_PI_BIN="$SB/pi-stub" TG_PI_MODEL="stub/model" TG_CHAT_ID='' STUB_OUT="$SB/out-owner" STUB_ARGS="$SB/args-owner" \
  STUB_CWD="$SB/cwd-owner" python3 examples/pi-bridge.py
grep -q "ответ стаба" "$SB/out-owner"
if grep -q -- "--chat-id" "$SB/out-owner"; then
  echo "test: владелец без TG_CHAT_ID не должен слать --chat-id" >&2; exit 1
fi
[ "$(cat "$SB/cwd-owner")" = "$(cd "$SB/work-owner" && pwd -P)" ]
python3 - "$SB/args-owner" <<'PYEOF'
import sys, uuid
args = open(sys.argv[1]).read().splitlines()
assert "[tg от владельца] привет от владельца" in args, args
sid = args[args.index("--session-id") + 1]
exp = str(uuid.uuid5(uuid.NAMESPACE_URL, "tg-bridge/pi-agent"))
assert sid == exp, (sid, exp)
PYEOF
# TG_CHAT_ID = chat_id владельца: всё ещё владелец (WORKDIR, сессия pi-agent), но --chat-id передаётся
printf 'привет' | XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/work-owner-id" TG_BIN="$SB/tg-stub" \
  TG_PI_BIN="$SB/pi-stub" TG_PI_MODEL="stub/model" TG_CHAT_ID=1 STUB_OUT="$SB/out-owner-id" \
  STUB_ARGS="$SB/args-owner-id" STUB_CWD="$SB/cwd-owner-id" python3 examples/pi-bridge.py
grep -q "ARGS: send --chat-id 1 -" "$SB/out-owner-id"
[ "$(cat "$SB/cwd-owner-id")" = "$(cd "$SB/work-owner-id" && pwd -P)" ]
python3 - "$SB/args-owner-id" <<'PYEOF'
import sys, uuid
args = open(sys.argv[1]).read().splitlines()
sid = args[args.index("--session-id") + 1]
exp = str(uuid.uuid5(uuid.NAMESPACE_URL, "tg-bridge/pi-agent"))
assert sid == exp, (sid, exp)
PYEOF
# ретрай run_pi: временная ошибка (429 rate limit) один раз → пауза 5 с и успех; TimeoutExpired не ретраится
cat > "$SB/pi-flaky" <<'STUB'
#!/bin/sh
if [ ! -f "$STUB_FLAG" ]; then
  : > "$STUB_FLAG"
  echo "Error: 429 rate limit exceeded" >&2
  exit 1
fi
echo "ответ после ретрая"
STUB
cat > "$SB/pi-always" <<'STUB'
#!/bin/sh
echo "503 overloaded, socket hang up" >&2
exit 1
STUB
chmod +x "$SB/pi-flaky" "$SB/pi-always"
XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/retry" TG_PI_BIN="$SB/pi-flaky" TG_CHAT_ID='' STUB_FLAG="$SB/flaky.flag" \
  python3 - <<'PYEOF'
import importlib.machinery, importlib.util, subprocess, types
loader = importlib.machinery.SourceFileLoader("pi_bridge", "examples/pi-bridge.py")
spec = importlib.util.spec_from_loader("pi_bridge", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
assert not m.IS_FAMILY and m.CHAT is None
sleeps = []
real_time = m.time
m.time = types.SimpleNamespace(sleep=sleeps.append, time=real_time.time)
m.WORKDIR.mkdir(parents=True, exist_ok=True)
rc, out, err = m.run_pi("вопрос", "stub/model", "sess", m.WORKDIR, 30)
assert rc == 0 and out == "ответ после ретрая", (rc, out, err)
assert sleeps == [5], sleeps
calls = []
def fake_run(*a, **kw):
    calls.append(1)
    raise subprocess.TimeoutExpired("pi", 30)
real_run = m.subprocess.run
m.subprocess.run = fake_run
rc, out, err = m.run_pi("вопрос", "stub/model", "sess", m.WORKDIR, 30)
m.subprocess.run = real_run
assert rc == 1 and len(calls) == 1 and sleeps == [5], (rc, err, calls, sleeps)
PYEOF
# исчерпание 3 попыток: паузы 5 и 15 с, потом ошибка
XDG_CONFIG_HOME="$SB/cfg" TG_PI_DIR="$SB/retry2" TG_PI_BIN="$SB/pi-always" TG_CHAT_ID='' python3 - <<'PYEOF'
import importlib.machinery, importlib.util, types
loader = importlib.machinery.SourceFileLoader("pi_bridge", "examples/pi-bridge.py")
spec = importlib.util.spec_from_loader("pi_bridge", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
sleeps = []
real_time = m.time
m.time = types.SimpleNamespace(sleep=sleeps.append, time=real_time.time)
m.WORKDIR.mkdir(parents=True, exist_ok=True)
rc, out, err = m.run_pi("вопрос", "stub/model", "sess", m.WORKDIR, 30)
assert rc == 1 and "overloaded" in err, (rc, out, err)
assert sleeps == [5, 15], sleeps
PYEOF
rm -rf "$SB"

say "песочница: read-only инструменты семьи (стабы)"
SB="$(mktemp -d)"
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

say "приглашения (tg invite, регистрация в watch_loop)"
SB="$(mktemp -d)"
mkdir -p "$SB/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2],"deliver_cmd":"echo hi"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, re, stat, sys, time
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
SB = sys.argv[1]
inv_path = m.CFG_DIR / "invites.json"

def run_invite(argv):
    out = io.StringIO()
    try:
        with contextlib.redirect_stdout(out):
            m.invite(argv)
    except SystemExit as e:
        return None, str(e)
    return out.getvalue(), None

# создание: код 8 символов A-Z2-7, файл 600, expires ≈ now+24ч
out, err = run_invite([])
assert err is None, err
code1 = [w for w in out.split() if re.fullmatch(r"[A-Z2-7]{8}", w)]
assert len(code1) == 1, out
code1 = code1[0]
assert "Отправь этот код боту одним сообщением в течение 24 ч" in out, out
assert inv_path.exists() and stat.S_IMODE(inv_path.stat().st_mode) == 0o600, oct(inv_path.stat().st_mode)
items = json.loads(inv_path.read_text())
assert len(items) == 1, items
x = items[0]
assert x["code"] == code1 and x["used_by"] is None and x["used_at"] is None, x
assert abs(x["expires"] - (time.time() + 24 * 3600)) < 60, x

# --ttl 5 и ошибки на невалидный ttl
out, err = run_invite(["--ttl", "5"])
assert err is None and "в течение 5 ч" in out, (out, err)
code2 = [w for w in out.split() if re.fullmatch(r"[A-Z2-7]{8}", w)][0]
assert code2 != code1, (code1, code2)
for bad in (["--ttl", "0"], ["--ttl", "169"], ["--ttl", "abc"], ["--ttl"], ["--ttl", "-3"]):
    out, err = run_invite(bad)
    assert out is None and err, (bad, out, err)
assert len(json.loads(inv_path.read_text())) == 2, "невалидный --ttl не должен создавать код"

# истёкший неиспользованный выкидывается при создании; использованный/активный остаются
items = json.loads(inv_path.read_text())
items.append({"code": "OLDCODE2", "expires": int(time.time()) - 10, "used_by": None, "used_at": None})
items.append({"code": "USEDOLD2", "expires": int(time.time()) - 10, "used_by": 77, "used_at": 1})
inv_path.write_text(json.dumps(items)); inv_path.chmod(0o600)
out, err = run_invite(["--ttl", "1"])
assert err is None, err
codes = [i["code"] for i in json.loads(inv_path.read_text())]
assert "OLDCODE2" not in codes, codes
assert "USEDOLD2" in codes and code1 in codes and code2 in codes, codes
code3 = [w for w in out.split() if re.fullmatch(r"[A-Z2-7]{8}", w)][0]

# list: только активные (без истёкшего и использованного), с остатком часов
out, err = run_invite(["list"])
assert err is None, err
assert code1 in out and code2 in out and code3 in out, out
assert "ч" in out and "USEDOLD2" not in out, out
# revoke: регистр не важен, удаляет; повторный — ошибка
out, err = run_invite(["revoke", code1.lower()])
assert err is None, err
assert code1 not in [i["code"] for i in json.loads(inv_path.read_text())]
out, err = run_invite(["revoke", code1])
assert out is None and "не найден" in (err or ""), (out, err)
# _invite_match: активный совпадает (регистр/пробелы), истёкший и использованный — нет
assert m._invite_match("  " + code2.lower() + "\n")["code"] == code2
assert m._invite_match("nope") is None and m._invite_match("") is None
assert m._invite_match(code2, now=time.time() + 10 * 3600) is None
assert m._invite_match("USEDOLD2") is None
PYEOF
rm -rf "$SB"

# watch_loop: регистрация по коду, подсказка один раз, повтор/истёкший код не регистрируют
SB="$(mktemp -d)"
mkdir -p "$SB/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2],"deliver_cmd":"echo hi"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, stat, sys, time
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
SB = sys.argv[1]
active = m._invite_new(24)
# добавляем истёкший код вручную (создание его бы выкинуло)
items = m._invite_load()
items.append({"code": "EXPIRE22", "expires": int(time.time()) - 5, "used_by": None, "used_at": None})
m._invite_save(items)
inv_path = m.CFG_DIR / "invites.json"
cfg_path = m.CFG_DIR / "config.json"

delivered, sent = [], []
batches = [[
    {"update_id": 1, "message": {"message_id": 1, "chat": {"id": 500, "username": "vasya"}, "text": "  " + active.lower() + " "}},
    {"update_id": 2, "message": {"message_id": 2, "chat": {"id": 500, "username": "vasya"}, "text": "привет"}},
    {"update_id": 3, "message": {"message_id": 3, "chat": {"id": 501}, "text": active}},  # код уже использован
    {"update_id": 4, "message": {"message_id": 4, "chat": {"id": 501}, "text": "ещё раз"}},  # без повторной подсказки
    {"update_id": 5, "message": {"message_id": 5, "chat": {"id": 502}, "text": "EXPIRE22"}},  # истёкший код
    {"update_id": 6, "message": {"message_id": 6, "chat": {"id": 503}, "text": "просто текст"}},
    {"update_id": 7, "message": {"message_id": 7, "chat": {"id": 503}, "text": "и ещё текст"}},
]]
def fake_deliver(text, chat_id=None):
    delivered.append((chat_id, text))
    return True
def fake_api(method, **params):
    if method == "getUpdates":
        if batches:
            return batches.pop(0)
        raise SystemExit
    if method == "sendMessage":
        sent.append((params["chat_id"], params["text"]))
        return {"message_id": len(sent)}
    raise AssertionError(method)
m._deliver = fake_deliver
m.api = fake_api
out = io.StringIO()
with contextlib.redirect_stdout(out):
    try:
        m.watch_loop()
    except SystemExit:
        pass

# 1) код-сообщение агенту не доставлено; обычное сообщение нового чата — доставлено (CFG обновлён)
assert delivered == [(500, "привет")], delivered
# 2) config.json: allowed_chats пополнен, прочие поля целы, права 600
cfg = json.loads(cfg_path.read_text())
assert cfg["allowed_chats"] == [2, 500], cfg
assert cfg["token"] == "x" and cfg["chat_id"] == 1 and cfg["deliver_cmd"] == "echo hi", cfg
assert stat.S_IMODE(cfg_path.stat().st_mode) == 0o600, oct(cfg_path.stat().st_mode)
assert m._chat_allowed(500) is True and m._chat_allowed(501) is False, "CFG в памяти не обновлён"
# 3) invites.json: код помечен used_by/used_at, 600
inv = [x for x in json.loads(inv_path.read_text()) if x["code"] == active][0]
assert inv["used_by"] == 500 and isinstance(inv["used_at"], int) and inv["used_at"] > 0, inv
assert stat.S_IMODE(inv_path.stat().st_mode) == 0o600, oct(inv_path.stat().st_mode)
# 4) ответы новому чату и владельцу
OPEN_OK = "Доступ открыт! Просто напиши вопрос — ассистент ответит. Команды: /help"
HINT = "Это личный бот. Попроси у владельца код приглашения и отправь его сюда одним сообщением."
to500 = [t for c, t in sent if c == 500]
assert to500 == [OPEN_OK], to500
to_owner = [t for c, t in sent if c == 1]
assert len(to_owner) == 1 and "Зарегистрирован чат 500" in to_owner[0] and "vasya" in to_owner[0], to_owner
assert "по приглашению" in to_owner[0] and "deliver_cmd" not in to_owner[0], to_owner
# 5) подсказка: 501 (повторный код), 502 (истёкший), 503 (посторонний текст) — ровно по разу
for c in (501, 502, 503):
    assert [t for x, t in sent if x == c] == [HINT], (c, sent)
# 6) state.json: hinted без дублей, offset сохранён
st = json.loads(m.STATE.read_text())
assert st["hinted"] == [501, 502, 503], st
assert st["offset"] == 7, st
# 7) код не зарегистрировал чужие чаты
cfg = json.loads(cfg_path.read_text())
assert cfg["allowed_chats"] == [2, 500], cfg
assert "зарегистрирован чат 500" in out.getvalue(), out.getvalue()
PYEOF
rm -rf "$SB"

# предупреждение владельцу при регистрации без deliver_cmd
SB="$(mktemp -d)"
mkdir -p "$SB/tg-bridge"
printf '{"token":"x","chat_id":1}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, json, sys
loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
spec = importlib.util.spec_from_loader("tg", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m)
code = m._invite_new(24)
sent, delivered = [], []
batches = [[{"update_id": 1, "message": {"message_id": 1, "chat": {"id": 600, "first_name": "Аня"}, "text": code}}]]
def fake_deliver(text, chat_id=None):
    delivered.append((chat_id, text)); return True
def fake_api(method, **params):
    if method == "getUpdates":
        if batches: return batches.pop(0)
        raise SystemExit
    if method == "sendMessage":
        sent.append((params["chat_id"], params["text"])); return {"message_id": 1}
    raise AssertionError(method)
m._deliver = fake_deliver
m.api = fake_api
with contextlib.redirect_stdout(io.StringIO()):
    try:
        m.watch_loop()
    except SystemExit:
        pass
assert delivered == [], delivered
to_owner = [t for c, t in sent if c == 1]
assert len(to_owner) == 1, to_owner
assert "Зарегистрирован чат 600" in to_owner[0] and "Аня" in to_owner[0], to_owner
assert "без deliver_cmd семейные чаты не получают ответов (только облачный режим)" in to_owner[0], to_owner
assert [t for c, t in sent if c == 600] == ["Доступ открыт! Просто напиши вопрос — ассистент ответит. Команды: /help"], sent
assert json.loads((m.CFG_DIR / "config.json").read_text())["allowed_chats"] == [600]
PYEOF
rm -rf "$SB"

say "команда /invite (стабы)"
SB="$(mktemp -d)"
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

say "OK"
