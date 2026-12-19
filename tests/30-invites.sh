#!/usr/bin/env sh
# Приглашения (tg invite, регистрация в watch_loop). Часть проверок: sh test.sh [фильтр] или sh tests/30-invites.sh.
set -eu
cd "$(dirname "$0")/.."
. tests/lib.sh
say "приглашения (tg invite, регистрация в watch_loop)"
newsb
mkdir -p "$SB/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2],"deliver_cmd":"echo hi"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import contextlib, io, json, re, stat, sys, time
import tests.tgload
m = tests.tgload.load()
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
newsb
mkdir -p "$SB/tg-bridge"
printf '{"token":"x","chat_id":1,"allowed_chats":[2],"deliver_cmd":"echo hi"}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import contextlib, io, json, stat, sys, time
import tests.tgload
m = tests.tgload.load()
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
newsb
mkdir -p "$SB/tg-bridge"
printf '{"token":"x","chat_id":1}\n' > "$SB/tg-bridge/config.json"
XDG_CONFIG_HOME="$SB" python3 - "$SB" <<'PYEOF'
import contextlib, io, json, sys
import tests.tgload
m = tests.tgload.load()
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
