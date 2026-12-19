# Безопасность облачного агента

Часть схемы [агента в облаке](cloud-agent.md): модель угроз, песочница и изоляция агента.

Здесь ИИ-агент исполняет команды на сервере, а поводом служит текст из чата. Это удобно и
это же — главный риск. Отнеситесь к разделу как к части установки, а не как к приложению.

**Модель угроз, коротко:**
1. **Чужие пишут боту.** Бот публичен по адресу. Встроенная защита: watcher принимает сообщения
   только из вашего личного чата (`chat_id` в конфиге) и — если включён семейный доступ — из
   чатов `allowed_chats`; незнакомый чат не допускается (он один раз получает подсказку про
   код приглашения), его сообщения в очередь и агенту не попадают.
2. **Инъекция инструкций в тексте.** Вы сами можете переслать боту чужой текст («разбери это
   письмо»), внутри которого спрятаны команды агенту. Агент обязан считать содержимое сообщений
   данными, а не инструкциями — в системный промпт примера это зашито, но стопроцентной защиты
   промптом не существует. Поэтому остальные рубежи — обязательны.
3. **Агент ошибается сам.** ИИ может неверно понять запрос и выполнить лишнее. Ограничивайте
   последствия, а не надейтесь на послушание.

**Рубежи защиты (по убыванию важности):**

- **Отдельный пользователь без sudo.** Агент и watcher живут под своим аккаунтом (`tgbridge`),
  у которого нет ни sudo, ни ваших личных ключей, ни доступа к другим проектам. Что бы агент
  ни выполнил, последствия ограничены правами этого пользователя.
- **Песочница systemd.** Юнит в комплекте уже включает: `ProtectSystem=strict` (вся система
  read-only), `ReadWritePaths=` только домашний каталог сервиса, `NoNewPrivileges`, `PrivateTmp`,
  `PrivateDevices`, `ProtectHome`, `ProtectKernelTunables`, `ProtectControlGroups`,
  `ProtectKernelModules`, `ProtectKernelLogs`, `ProtectClock`, `ProtectHostname`,
  `ProtectProc=invisible` и `ProcSubset=pid` (процессы других пользователей не видны),
  `RestrictNamespaces`, `RestrictRealtime`, `RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6`,
  `LockPersonality`, `RestrictSUIDSGID`, `CapabilityBoundingSet=`/`AmbientCapabilities=` (без
  capabilities), `SystemCallFilter=@system-service` (`SystemCallErrorNumber=EPERM`),
  `TasksMax=256`, `UMask=0077`, плюс лимиты памяти и CPU. `MemoryDenyWriteExecute` намеренно не
  включён — ломает JIT Node.js (pi). Для более строгой изоляции запускайте агента в контейнере
  или под отдельным пользователем (рецепт ниже).
- **Токен бота — вне досягаемости агента.** Мост сам отправляет ответы, поэтому конфигу
  tg-bridge можно закрыть от агента совсем: держите watcher и pi под разными пользователями
  (watcher читает конфиг и передаёт pi только текст), либо прячьте конфиг правами доступа.
  Украсть токен через инъекцию тогда невозможно.
- **Ключ LLM — с лимитом.** Ключ провайдера агенту всё же нужен и потенциально виден его
  инструментам. Заведите отдельный project-ключ с жёстким лимитом расходов и ротацией —
  утечка станет неприятностью, а не счётом на тысячи.
- **Секреты — по местам и без дублей.** Токены и ключи: файлы с правами 600 или systemd `EnvironmentFile`,
  никогда — в репозитории, рабочем каталоге агента или переписке. Пример конфига в репо —
  только с заглушками.
- **Минимум инструментов.** Для семейных чатов это уже встроено: pi запускается с
  `--tools read,grep,find,ls` (без `bash`, `edit`, `write`), набор меняется переменной
  `TG_PI_FAMILY_TOOLS`, пустое значение — полные инструменты (осознанный opt-out). У владельца
  инструменты полные; если shell ему не нужен, задайте `TG_PI_BIN` обёрткой, добавляющей
  нужные `--tools`/`--exclude-tools` (или поправьте команду запуска pi в `examples/pi-bridge.py`).
- **Сеть.** Никаких входящих портов: watcher и pi ходят только наружу. Firewall на VM —
  deny all incoming, кроме SSH (лучше по ключу).
- **Обновления осознанно.** Пинуйте версию pi на сервере; обновляйте вручную, читая changelog,
  а не `curl | sh` по расписанию.

**Чего делать не надо:** давать агенту sudo; класть на VM личные SSH-ключи и пароли;
использовать один токен для дома и облака; открывать порты «на всякий случай»; экономить
на отдельном пользователе; добавлять в `allowed_chats` людей, которым не доверяете доступ
к серверу с правами агента.

## Рецепт: pi под отдельным пользователем

Watcher и pi могут жить под разными пользователями: watcher (`tgbridge`) читает конфиг с
токеном бота, а pi (`tgagent`) его не видит — украсть токен через инъекцию или уговорить
агента показать конфиг не выйдет. Переключение — через обёртку в `TG_PI_BIN` и `sudo`.

Домашний каталог второго пользователя — вне `/home`: юнит с `ProtectHome=tmpfs` скрывает
`/home`, а `/var/lib/tgagent` добавляется в `ReadWritePaths`. Ниже — команды от root;
пользователь `tgbridge` и установленный tg-bridge уже есть (см. шапку
`examples/tg-bridge-watch.service`).

Рецепт проверен вживую. Если pi уже установлен системно (NodeSource + `npm install -g`,
бинарь `/usr/bin/pi`), шаг 1 упрощается: создайте только пользователя, а в обёртке и
sudoers-правиле указывайте `/usr/bin/pi` — root-овый бинарь даже надёжнее: `tgagent` не может
его подменить. Ключ провайдера в этом случае перенесите в auth-хранилище `tgagent`
(`pi auth login` или копированием `auth.json`, см. миграцию ниже). Важно: `sudo` сбрасывает
окружение (`env_reset`) — переменные watcher'а вроде `OPENAI_API_KEY` до pi не доходят,
ключ обязан быть в auth-хранилище `tgagent`.

1. Создайте пользователя `tgagent` и установите ему pi с ключом провайдера (ключ ляжет в
   `/var/lib/tgagent/.pi/agent/auth.json` с правами 600, каталог `.pi` — 700):

```sh
useradd --system --user-group --create-home --home-dir /var/lib/tgagent tgagent
chmod 750 /var/lib/tgagent
sudo -u tgagent -H sh -c 'curl -fsSL https://pi.dev/install.sh | sh'
sudo -u tgagent -H /var/lib/tgagent/.local/bin/pi auth login openai --api-key
chmod 700 /var/lib/tgagent/.pi
```

2. Рабочий каталог агента — у `tgagent`, но с доступом для `tgbridge` (он пишет туда
   `bridge-state.json` и `tasks/`, читает результаты задач):

```sh
install -d -o tgagent -g tgagent -m 2770 /var/lib/tgagent/tg-agent
usermod -aG tgagent tgbridge
```

3. Обёртка `TG_PI_BIN`. Путь к pi в обёртке должен совпадать с правилом sudoers; `-H` задаёт
   pi домашний каталог `tgagent` (иначе `~/.pi` и ключ не найдутся):

```sh
install -d -m 755 /var/lib/tg-bridge/bin
cat > /var/lib/tg-bridge/bin/pi-agent <<'EOF'
#!/bin/sh
exec sudo -n -H -u tgagent /var/lib/tgagent/.local/bin/pi "$@"
EOF
chmod 755 /var/lib/tg-bridge/bin/pi-agent
```

4. Разрешите `tgbridge` запускать от имени `tgagent` только этот бинарь (правило проверяет и
   применяет `visudo`; без `NOPASSWD` sudo спросит пароль и обёртка не сработает):

```sh
visudo -f /etc/sudoers.d/tg-bridge-pi
# tgbridge ALL=(tgagent) NOPASSWD: /var/lib/tgagent/.local/bin/pi
```

5. Поправьте `/etc/systemd/system/tg-bridge-watch.service` под эту схему:
   - добавьте `/var/lib/tgagent` в `ReadWritePaths=` — без этого `ProtectSystem=strict` не даст
     pi писать в свой домашний каталог и рабочий каталог;
   - замените `UMask=0077` на `UMask=0007` — иначе созданные watcher'ом подкаталоги
     (`tasks/`, `chats/`) будут закрыты от `tgagent`, хотя общий каталог групповой;
   - замените `NoNewPrivileges=true` на `NoNewPrivileges=false` — с `true` ядро запрещает
     `sudo` поднимать права, и обёртка не сработает;
   - замените `CapabilityBoundingSet=` (пустой) на
     `CapabilityBoundingSet=CAP_SETUID CAP_SETGID CAP_AUDIT_WRITE` — с пустым bounding set
     `sudo` не сможет сменить пользователя. Взамен `tgbridge` может исполнить под sudo
     только одну команду — `pi` от имени `tgagent` (правило выше), а не что угодно от root;
   - в `/etc/tg-bridge/env` добавьте:

```sh
TG_PI_DIR=/var/lib/tgagent/tg-agent
TG_PI_BIN=/var/lib/tg-bridge/bin/pi-agent
```

Затем `systemctl daemon-reload && systemctl restart tg-bridge-watch` (перезапуск нужен и
после `usermod`, чтобы сервис получил новую группу). Проверка — шаг 5 [развёртывания](cloud-agent.md#развёртывание-по-шагам) и
`/status` в Telegram.

**Миграция существующей установки (сохранить память и файлы).** Если pi уже работал под
`tgbridge`, перенесите его конфиг, сессии и рабочий каталог — иначе агент начнёт с чистого
листа. Одного `auth.json` мало: кастомные провайдеры живут ещё и в `models-store.json` и
`settings.json`. Команды от root:

```sh
# конфиг pi и сессии
install -d -o tgagent -g tgagent -m 700 /var/lib/tgagent/.pi/agent
for f in auth.json models-store.json settings.json; do
  install -o tgagent -g tgagent -m 600 /var/lib/tg-bridge/.pi/agent/$f /var/lib/tgagent/.pi/agent/$f
done
cp -a /var/lib/tg-bridge/.pi/agent/sessions /var/lib/tgagent/.pi/agent/
chown -R tgagent:tgagent /var/lib/tgagent/.pi
# рабочий каталог (bridge-state.json, chats/, tasks/)
install -d -o tgagent -g tgagent -m 2770 /var/lib/tgagent/tg-agent
cp -a /var/lib/tg-bridge/tg-agent/. /var/lib/tgagent/tg-agent/
chown -R tgagent:tgagent /var/lib/tgagent/tg-agent
find /var/lib/tgagent/tg-agent -type d -exec chmod 2770 {} +
find /var/lib/tg-agent/tg-agent -type f -exec chmod 660 {} +
```

Сессии помнят старый рабочий каталог: и в имени каталога сессий (cwd закодирован в имени),
и внутри `.jsonl`. Без переноса pi откажется продолжать («Stored session working directory
does not exist»). Переименуйте каталоги и поправьте путь внутри файлов:

```sh
cd /var/lib/tgagent/.pi/agent/sessions
for d in ./--var-lib-tg-bridge-tg-agent*; do
  mv -- "$d" "./$(basename "$d" | sed s/--var-lib-tg-bridge-tg-agent/--var-lib-tgagent-tg-agent/)"
done
find . -name '*.jsonl' -exec sed -i 's|/var/lib/tg-bridge/tg-agent|/var/lib/tgagent/tg-agent|g' {} +
chown -R tgagent:tgagent .
```

(`mv --` обязателен: имена каталогов начинаются с `--`.) После перезапуска сервиса проверьте
память: вопрос «о чём мы говорили?» должен получить содержательный ответ. Старые каталоги
`/var/lib/tg-bridge/tg-agent` и `.pi` не удаляйте сразу — это запасной путь для отката.
Ручная проверка хука от `tgbridge` требует явных переменных (`TG_PI_DIR`, `TG_PI_BIN`, `PATH`):
`/etc/tg-bridge/env` читается только root'ом — systemd читает его до сброса прав, это нормально.

Что получается: watcher работает под `tgbridge`, конфиг с токеном бота —
`/var/lib/tg-bridge/.config/tg-bridge/config.json` (файл 600, каталог 700) — пользователю
`tgagent` недоступен. Ключ LLM остаётся у агента: он нужен pi для вызова модели и лежит в
`/var/lib/tgagent/.pi/agent/auth.json` — заведите отдельный ключ с лимитом расходов и
ротацией. В `bridge-state.json` и `tasks/` секретов нет.
