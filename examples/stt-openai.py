#!/usr/bin/env python3
"""Хук распознавания речи (stt_cmd) через OpenAI Whisper API.

Подключение: в ~/.config/tg-bridge/config.json добавьте
  "stt_cmd": "python3 ~/.local/share/tg-bridge/examples/stt-openai.py"
Ключ: переменная окружения OPENAI_API_KEY (для systemd — в EnvironmentFile).
Если ключ хранится в auth-хранилище pi, дубль не нужен — оберните вызов:
  OPENAI_API_KEY="$(pi auth print-api-key --provider openai)" exec python3 stt-openai.py
Модель: TG_STT_MODEL (по умолчанию whisper-1), язык: TG_STT_LANG (необязательно, напр. ru).

Вход: байты аудио в stdin; путь к тому же файлу — в TG_VOICE_FILE. Выход: текст в stdout.
Код выхода 0 — распознано; ненулевой — watcher пометит голосовое как нераспознанное.
Цена вопроса: ~$0.006 за минуту аудио (whisper-1). Лимит файла API — 25 МБ.
"""
import json, os, sys, urllib.request, uuid

def main():
    key = os.environ.get("OPENAI_API_KEY")
    if not key:
        sys.exit("stt-openai: нет OPENAI_API_KEY в окружении")
    data = sys.stdin.buffer.read()
    if not data and os.environ.get("TG_VOICE_FILE"):
        with open(os.environ["TG_VOICE_FILE"], "rb") as f:
            data = f.read()
    if not data:
        sys.exit("stt-openai: пустой вход (нет аудио)")
    boundary = uuid.uuid4().hex
    fields = {"model": os.environ.get("TG_STT_MODEL", "whisper-1")}
    if os.environ.get("TG_STT_LANG"):
        fields["language"] = os.environ["TG_STT_LANG"]
    body = b""
    for k, v in fields.items():
        body += (f"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n").encode()
    body += (f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.ogg\"\r\n"
             "Content-Type: application/octet-stream\r\n\r\n").encode() + data + b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    req = urllib.request.Request("https://api.openai.com/v1/audio/transcriptions", data=body,
                                 headers={"Authorization": f"Bearer {key}",
                                          "Content-Type": f"multipart/form-data; boundary={boundary}"})
    with urllib.request.urlopen(req, timeout=120) as r:
        text = json.load(r).get("text", "").strip()
    if not text:
        sys.exit("stt-openai: пустая транскрипция")
    print(text)

if __name__ == "__main__":
    main()
