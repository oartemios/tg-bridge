#!/usr/bin/env sh
# Голосовые (stt_cmd, стабы). Часть проверок: sh test.sh [фильтр] или sh tests/12-voice.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "голосовые (stt_cmd, стабы)"
newsb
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
import os, sys
import tests.tgload
m = tests.tgload.load()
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
import os, sys
import tests.tgload
m = tests.tgload.load()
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

import tests.tgload
m = tests.tgload.load()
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

import tests.tgload
m = tests.tgload.load()
def no_net(*a, **kw):
    raise AssertionError("без stt_cmd сеть не нужна")
m.api = no_net
m.urllib.request.urlopen = no_net
out = m.msg_text({"message_id": 7, "voice": {"file_id": "f1", "duration": 4}}, [])
assert out == "<голосовое, 4 сек: stt_cmd не настроен>", out
PYEOF
rm -rf "$SB"
