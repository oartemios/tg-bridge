# Общие хелперы проверок: секции и песочные каталоги с очисткой при любом выходе.
# Подключается из tests/NN-*.sh; рабочий каталог — корень репо.
say() { printf '\n== %s\n' "$*"; }
TEST_TMP="$(mktemp -d)"
trap 'rm -rf "$TEST_TMP"' EXIT
# tests.tgload импортируется и из python3 - (stdin), и из скриптов в песочнице
export PYTHONPATH="$PWD${PYTHONPATH:+:$PYTHONPATH}"
# SB используется в подключающем файле проверки
# shellcheck disable=SC2034
newsb() { SB="$(mktemp -d "$TEST_TMP/sb.XXXXXX")"; }
