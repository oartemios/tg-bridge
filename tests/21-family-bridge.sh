#!/usr/bin/env sh
# Семейный доступ и ретраи (pi-bridge, стабы). Часть проверок: sh test.sh [фильтр] или sh tests/21-family-bridge.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "семейный доступ и ретраи (pi-bridge, стабы)"
newsb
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
import importlib.machinery, importlib.util
import subprocess, types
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
import importlib.machinery, importlib.util
import types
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
