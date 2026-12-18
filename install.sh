#!/usr/bin/env sh
# Установка/переapply TG-моста Freehand. Идемпотентно.
# Одна публичная команда (ставит и обновляет):
#   curl -fsSL https://raw.githubusercontent.com/oartemios/freehand-telegram/main/install.sh | sh
# Локально из клона: sh install.sh.
# Режимы: рядом с файлами репо — применяет; иначе сам клонирует/обновляет репо
# в ~/.freehand/telegram-integration (переопределяется FREEHAND_TELEGRAM_HOME) и применяет оттуда.
set -eu
HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || HERE=""
if [ -z "$HERE" ] || [ ! -f "$HERE/bin/tg" ]; then
  TARGET="${FREEHAND_TELEGRAM_HOME:-$HOME/.freehand/telegram-integration}"
  mkdir -p "$(dirname "$TARGET")"
  if [ -d "$TARGET/.git" ]; then
    git -C "$TARGET" pull --ff-only --quiet || echo "install: pull не удался — применяю локальную копию" >&2
  elif [ -f "$TARGET/install.sh" ]; then
    : # существующая копия без git
  elif command -v git >/dev/null 2>&1 && git clone --depth 1 --quiet https://github.com/oartemios/freehand-telegram.git "$TARGET"; then
    :
  else
    command -v curl >/dev/null 2>&1 || { echo "install: нужны git или curl" >&2; exit 1; }
    TMP="$(mktemp -d)"
    curl -fsSL https://codeload.github.com/oartemios/freehand-telegram/tar.gz/refs/heads/main | tar -xz -C "$TMP"
    mkdir -p "$TARGET"
    cp -R "$TMP/freehand-telegram-main/." "$TARGET/"
    rm -rf "$TMP"
  fi
  exec sh "$TARGET/install.sh"
fi

mkdir -p ~/.local/bin
cp "$HERE/bin/tg" ~/.local/bin/tg
chmod +x ~/.local/bin/tg
mkdir -p ~/.freehand/skills/telegram-bot
cp "$HERE/SKILL.md" ~/.freehand/skills/telegram-bot/SKILL.md
mkdir -p ~/.config/freehand-telegram
chmod 700 ~/.config/freehand-telegram
if [ ! -e ~/.config/freehand-telegram/config.example.json ]; then
  cp "$HERE/config.example.json" ~/.config/freehand-telegram/config.example.json
fi
echo "готово: ~/.local/bin/tg, скилл telegram-bot, пример конфига"
echo "настройка: токен BotFather + chat id в ~/.config/freehand-telegram/config.json (600), см. README"
