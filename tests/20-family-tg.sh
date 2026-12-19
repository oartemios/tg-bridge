#!/usr/bin/env sh
# Семейный доступ и ретраи (bin/tg). Часть проверок: sh test.sh [фильтр] или sh tests/20-family-tg.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "семейный доступ и ретраи (bin/tg)"
newsb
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
import sys
import tests.tgload
m = tests.tgload.load()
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
import json, sys
import tests.tgload
m = tests.tgload.load()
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
import contextlib, io
import tests.tgload
m = tests.tgload.load()
out = io.StringIO()
with contextlib.redirect_stdout(out):
    ok = m._deliver("семейное без хука", 2)
assert ok is True, ok
assert "семейные чаты требуют deliver_cmd" in out.getvalue(), out.getvalue()
PYEOF
# tg send --chat-id: посторонний чат — ошибка до сети, разрешённый — api с его chat_id, текст без флага
XDG_CONFIG_HOME="$SB" python3 - <<'PYEOF'

import tests.tgload
m = tests.tgload.load()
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
import io, urllib.error
import tests.tgload
m = tests.tgload.load()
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
