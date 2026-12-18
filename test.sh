#!/usr/bin/env sh
# Проверки канала: синтаксис, версия, сборка архива, установка из архива в песочный HOME.
# Локально: sh test.sh. В CI запускается на Linux и macOS (.github/workflows/ci.yml).
set -eu
cd "$(dirname "$0")"
say() { printf '\n== %s\n' "$*"; }

say "синтаксис"
python3 -m py_compile bin/tg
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
say "OK"
