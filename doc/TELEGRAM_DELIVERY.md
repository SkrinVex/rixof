# Отправка сборок Rixof в Telegram (инструкция для ИИ-агентов и разработчика)

Этот механизм позволяет в любой сессии одной командой отправлять зашифрованные релизные сборки (**Android APK** и **Windows x86_64 ZIP**) напрямую в личный чат `@SkrinVex` через бота `@nyxora_fsender_bot` и собственный локальный **Telegram Bot API Server** в Dokploy (поддержка файлов до **2 ГБ** вместо лимита 50 МБ у публичного `api.telegram.org`).

## Где хранятся секреты
- Файл секретов: `/home/komari/.rixof_secrets/telegram.env` (права `600`, **никогда не коммитится в Git**).
- Поля файла:
  - `TG_BOT_TOKEN` — токен бота `@nyxora_fsender_bot`.
  - `TG_BOT_API_URL` — базовый URL локального Telegram Bot API сервера в Dokploy (развёрнут на `https://tgapi-rixof.nyxora.top`).
  - `TG_BOT_API_KEY` — секретный ключ заголовка `X-Rixof-Bot-Key` для reverse-proxy перед локальным Bot API.
  - `TG_ALLOWED_USERNAME="SkrinVex"` — жёсткий whitelist получателя.
  - `TG_CHAT_ID` — приватный `chat_id` пользователя `@SkrinVex` (определяется автоматически при первом `/start` боту и кэшируется).

## Инфраструктура и защита доступа
- **Сервер в Dokploy**: Compose-стек `rixof-tg-bot-api` (проект `SkrinVex`, домен `https://tgapi-rixof.nyxora.top`):
  - `tg-api` (`aiogram/telegram-bot-api:latest`, `TELEGRAM_LOCAL=1`, лимит отправки файлов до **2 ГБ**).
  - `tg-proxy` (`nginx:alpine`): принимает запросы **только** с валидным заголовком `X-Rixof-Bot-Key` и **только** для префикса бота `@nyxora_fsender_bot`; все остальные запросы получают `403 Forbidden`.
- **Клиентский скрипт `scripts/send_builds_tg.py`**:
  1. При первом запуске ищет `chat_id` в `getUpdates` **только** среди личных чатов (`chat.type == "private"`), где `username == SkrinVex` (без учёта регистра). Все остальные пользователи игнорируются.
  2. Перед **каждой** отправкой вызывает `getChat(chat_id)` и повторно проверяет, что получатель — именно личный чат `@SkrinVex`. Отправка любым другим пользователям или в группы заблокирована.

## Основные команды

> Локальный Bot API (`https://tgapi-rixof.nyxora.top`) уже развёрнут, бот уже переведён с облачного `api.telegram.org`, все ключи сохранены в `/home/komari/.rixof_secrets/telegram.env`. В новых сессиях дополнительная настройка не требуется.

### 1. Проверка статуса и привязки `@SkrinVex`
```bash
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py --check
```
Если `TG_CHAT_ID` ещё не привязан, `@SkrinVex` должен один раз отправить `/start` боту `@nyxora_fsender_bot` в Telegram.

### 2. Перепривязка локального Bot API (только если когда-то сменится сервер/домен)
```bash
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py \
  --logout-cloud \
  --set-api-url https://<НОВЫЙ_ДОМЕН_BOT_API>
```

### 3. Отправка сборок (для ИИ-агентов после `export_encrypted_release.sh`)
```bash
# Отправить сразу Android APK и Windows ZIP:
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py all

# С описанием обновления в подписи:
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py all --caption "Обновление 1.1.1: перегрев, утечка антифриза, фикс фоторежима Android"

# Только Android APK:
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py apk

# Только Windows x86_64 ZIP:
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py windows

# Только Linux x86_64 ZIP:
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py linux

# Любой произвольный файл:
python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py /path/to/file.zip
```

## Стандартный пайплайн релиза для будущих сессий ИИ
1. Собрать релизные пакеты:
   ```bash
   bash /home/komari/projects/rixof/rigs-of-rods/scripts/export_encrypted_release.sh all
   ```
2. Отправить их пользователю `@SkrinVex` в Telegram:
   ```bash
   python3 /home/komari/projects/rixof/rigs-of-rods/scripts/send_builds_tg.py all --caption "<краткий список изменений>"
   ```
