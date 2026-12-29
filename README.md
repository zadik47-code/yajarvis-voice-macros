# Голосовые макросы и цепочки (`voice-macros`)

Плагин для **YaJarvis 0.11.8** (Lua 5.4, `api: 1`, `min_core: 0.11.2`). Универсальный движок макросов: озвучивание, HTTP-запросы, вызовы других плагинов, OpenAI-совместимый API, отправка в Telegram напрямую или через `tg-sender`, паузы и условные проверки `is` / `is_contains`.

Автор плагина: **zadik47-code**. YaJarvis — проект **newfpv (NewFPV)**, плагин не является частью ядра.

## Возможности

- 4 встроенных макроса: «Доброе утро», «Проверка сети», «Быстрая заметка», «Спокойной ночи».
- Пользовательские макросы через инструменты `macro_create` / `macro_delete` и голосовые команды.
- Хранение макросов в `jarvis.store` (ключ `macros_v1`, право `storage`) — без `io`/`os`, песочница YaJarvis соблюдена.
- Шаги цепочки:
  - `say` — текст для озвучивания (`jarvis.say`, право `say`);
  - `fetch` — HTTP-запрос (`jarvis.fetch`, `method`, `headers`, `body`, `timeout_ms`);
  - `api` — запрос к OpenAI-совместимому API (`api_base_url` + `/chat/completions`, `api_key`, `api_model`);
  - `plugin` — вызов другого плагина через `jarvis.plugins.call` (`plugin`, `tool`, `args`, `timeout_ms`);
  - `tg` — отправка текста в Telegram: через `tg-sender` или напрямую по Bot API;
  - `delay` — пауза через `jarvis.timers.after` (без блокировки ядра).
- Условия на шаг: `is` (точное совпадение с результатом прошлого шага или HTTP-статусом) и `is_contains` (подстрока в результате прошлого шага). Настройки `is_enabled` и `is_strict_stop`.
- Переменные шаблонов: `{{input}}`, `{{last}}`, `{{netcheck_url}}`, `{{macro}}`.
- Голосовые команды: «запусти макрос …», «выполни макрос …», «запусти цепочку …», «макрос …», «цепочка …», «покажи макросы».

## Telegram: напрямую или через `tg-sender`

- Если `tg_use_direct` выключен, плагин сначала вызывает `tg-sender` (инструмент `send`), а при ошибке или отсутствии плагина пробует прямую отправку по `tg_bot_token` и `tg_chat_id`.
- Если `tg_use_direct` включён, отправка идёт напрямую через `https://api.telegram.org/bot<token>/sendMessage`.
- Для прямой отправки нужны `tg_bot_token` (от @BotFather) и `tg_chat_id` (числовой ID от @userinfobot). Плагин не отправит сообщение, если `chat_id` совпадает с ID бота из токена.
- При ошибке `tg-sender` в логе макроса видна причина; токен и API-ключ вырезаются из сообщений об ошибках.

## API-шаг

Настройки `api_base_url` (по умолчанию `https://cheaptoken.ru/v1`), `api_key`, `api_model`. Запрос идёт на `<api_base_url>/chat/completions` с заголовком `Authorization: Bearer <api_key>`. Хост должен входить в `network_allow` плагина: `cheaptoken.ru`, `*.cheaptoken.ru`, `api.openai.com`, `api.deepseek.com`. Для другого провайдера добавьте его хост в `network_allow` при установке (или используйте плагин как основу).

## Условия `is` / `is_contains`

Пример шага:

```json
{
  "type": "tg",
  "text": "Проверка сети: {{last}}",
  "is_contains": "200"
}
```

- `is` сравнивает результат прошлого шага с ожидаемым значением (для `fetch` также доступен HTTP-статус, например `"200"`).
- `is_contains` проверяет вхождение подстроки без учёта регистра в тексте прошлого шага или в HTTP-статусе.
- Если условие не выполнено, шаг пропускается. При `is_strict_stop: true` вся оставшаяся цепочка останавливается.
- Условия отключаются настройкой `is_enabled: false`.

## Инструменты ИИ-агента

| Инструмент | Назначение |
| --- | --- |
| `macro_run` | Запустить макрос по названию или id (`name`, необязательный `input`). |
| `macro_create` | Создать/обновить пользовательский макрос (`id`, `name`, `steps`, `description`). |
| `macro_list` | Список встроенных и пользовательских макросов. |
| `macro_delete` | Удалить пользовательский макрос по `id`. |

Встроенные макросы удалить нельзя — их можно выключить в настройках (`macro_morning`, `macro_netcheck`, `macro_quick_note`, `macro_night`).

## Пример своего макроса

```json
{
  "id": "work_mode",
  "name": "Режим работы",
  "description": "Проверяет API и присылает статус в Telegram",
  "steps": [
    { "type": "fetch", "url": "{{netcheck_url}}" },
    { "type": "tg", "text": "API: {{last}}", "is_contains": "200" },
    { "type": "say", "text": "Режим работы включён." }
  ]
}
```

Через инструмент `macro_create` передайте `id`, `name`, `description` и `steps` этим массивом.

## Права и ограничения

- `permissions`: `commands`, `tools`, `say`, `network`, `plugins`, `storage`, `timers`.
- `network_allow`: `api.telegram.org`, `cheaptoken.ru`, `*.cheaptoken.ru`, `api.openai.com`, `api.deepseek.com`. Шаг `fetch` может обращаться только к этим хостам (и к хостам, добавленным в `network_allow` при установке). `*.domain` не включает корневой `domain` — поэтому оба `cheaptoken.ru` и `*.cheaptoken.ru` указаны явно.
- Общий лимит времени вызова (инструмент/команда) — около 20 секунд; `delay` не блокирует вызов, а планирует продолжение через `jarvis.timers.after` (максимум 60 секунд, лимит 30 шагов).
- Лимит хранилища YaJarvis — 256 КБ; пользовательских макросов не больше 50; лог макроса обрезается до 60 строк.
- Запрещённые в песочнице API (`os`, `io`, `require`, `debug`, `coroutine`, `package`, `dofile`, `loadfile`, `load`, `collectgarbage`) не используются.
- В `main.lua` все вызовы `jarvis.fetch`, `jarvis.say`, `jarvis.store.*`, `jarvis.plugins.call`, `jarvis.timers.after`, `jarvis.json.*` обёрнуты в `pcall`.

## Установка

1. Скачайте `jarvis-plugin.zip` из релиза или из `/sdcard/Download/voice-macros-plugin.zip`.
2. В YaJarvis: Плагины → Установить из файла → выберите ZIP.
3. Настройте Telegram/API в настройках плагина, при необходимости включите/выключите встроенные цепочки.

## Проверка

Локально:

```sh
lua5.4 test.lua              # 16 групп проверок движка
python3 test_manifest.py     # манифест, права, sandbox, ZIP
luac5.4 -p main.lua
```

ZIP содержит только `plugin.json` и `main.lua` в корне.
