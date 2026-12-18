#!/usr/bin/env sh
# Установка/переapply TG-моста (харнес-агностик). Идемпотентно.
# Одна публичная команда (ставит и обновляет):
#   curl -fsSL https://raw.githubusercontent.com/oartemios/tg-bridge/main/install.sh | sh
# Локально из клона: sh install.sh.
# Режимы: рядом с файлами репо — применяет; иначе сам клонирует/обновляет репо
# в ~/.local/share/tg-bridge (переопределяется TG_BRIDGE_HOME) и применяет оттуда.
set -eu
HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd)" || HERE=""
if [ -z "$HERE" ] || [ ! -f "$HERE/bin/tg" ]; then
  TARGET="${TG_BRIDGE_HOME:-$HOME/.local/share/tg-bridge}"
  mkdir -p "$(dirname "$TARGET")"
  if [ -d "$TARGET/.git" ]; then
    git -C "$TARGET" pull --ff-only --quiet || echo "install: pull не удался — применяю локальную копию" >&2
  elif [ -f "$TARGET/install.sh" ]; then
    : # существующая копия без git
  elif command -v git >/dev/null 2>&1 && git clone --depth 1 --quiet https://github.com/oartemios/tg-bridge.git "$TARGET"; then
    :
  else
    command -v curl >/dev/null 2>&1 || { echo "install: нужны git или curl" >&2; exit 1; }
    TMP="$(mktemp -d)"
    curl -fsSL https://codeload.github.com/oartemios/tg-bridge/tar.gz/refs/heads/main | tar -xz -C "$TMP"
    mkdir -p "$TARGET"
    cp -R "$TMP/tg-bridge-main/." "$TARGET/"
    rm -rf "$TMP"
  fi
  exec sh "$TARGET/install.sh"
fi

mkdir -p ~/.local/bin
cp "$HERE/bin/tg" ~/.local/bin/tg
chmod +x ~/.local/bin/tg
for root in "$HOME/.freehand" "$HOME/.claude" "$HOME/.config/opencode" "$HOME/.codex"; do
  if [ -d "$root" ]; then
    mkdir -p "$root/skills/telegram-bot"
    cp "$HERE/SKILL.md" "$root/skills/telegram-bot/SKILL.md"
  fi
done
# grok (superagent-ai/grok-cli): конфиг в ~/.grok, скиллы читает из ~/.agents/skills
if [ -d "$HOME/.grok" ] || command -v grok >/dev/null 2>&1; then
  mkdir -p "$HOME/.agents/skills/telegram-bot"
  cp "$HERE/SKILL.md" "$HOME/.agents/skills/telegram-bot/SKILL.md"
fi
mkdir -p ~/.config/tg-bridge
chmod 700 ~/.config/tg-bridge
if [ ! -e ~/.config/tg-bridge/config.example.json ]; then
  cp "$HERE/config.example.json" ~/.config/tg-bridge/config.example.json
fi
VER="$("$HOME/.local/bin/tg" version 2>/dev/null || echo "tg (версия неизвестна)")"
echo "готово: $VER в ~/.local/bin/tg, скилл telegram-bot в обнаруженных харнесах, пример конфига"
echo "настройка: токен BotFather + chat id в ~/.config/tg-bridge/config.json (600), см. README"
