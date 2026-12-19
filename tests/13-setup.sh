#!/usr/bin/env sh
# Мастер setup: голосовые (--stt/--stt-key, стабы). Часть проверок: sh test.sh [фильтр] или sh tests/13-setup.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "мастер setup: голосовые (--stt/--stt-key, стабы)"
newsb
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
import contextlib, io, json, os, stat, subprocess, sys
key = sys.argv[1]
import tests.tgload
m = tests.tgload.load()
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
import json
import tests.tgload
m = tests.tgload.load()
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
import contextlib, io, json, stat, subprocess
import tests.tgload
m = tests.tgload.load()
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
import json, sys
assert not sys.stdin.isatty()
import tests.tgload
m = tests.tgload.load()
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
import importlib.machinery, importlib.util
import contextlib, io, json, sys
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
