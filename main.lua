-- Плагин «Голосовые макросы и цепочки» для YaJarvis (Lua 5.4, api 1, min_core 0.11.2).
-- Хранит макросы в jarvis.store, выполняет шаги say/fetch/api/plugin/tg/delay,
-- поддерживает условия is / is_contains и отправку в Telegram напрямую или через tg-sender.

local STORE_KEY = "macros_v1"
local DEFAULT_TIMEOUT_MS = 8000
local MIN_TIMEOUT_MS = 1000
local MAX_TIMEOUT_MS = 20000
local MAX_DELAY_SEC = 60
local MAX_STEPS = 30
local MAX_TEXT_LEN = 4096
local MAX_LOG_LINES = 60
local TELEGRAM_BASE = "https://api.telegram.org/bot"

local cfg = {
  enabled_global = true,
  notify_tg_on_run = false,
  macro_morning = true,
  macro_netcheck = true,
  macro_quick_note = true,
  macro_night = true,
  tg_use_direct = false,
  tg_bot_token = "",
  tg_chat_id = "",
  api_base_url = "https://cheaptoken.ru/v1",
  api_key = "",
  api_model = "deepseek-chat",
  netcheck_url = "https://cheaptoken.ru/v1/models",
  is_enabled = true,
  is_strict_stop = false,
}

local custom_macros = {}
local init_done = false

local VALID_STEP_TYPES = {
  say = true,
  fetch = true,
  api = true,
  tg = true,
  plugin = true,
  delay = true,
}

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize_text(raw)
  local s = tostring(raw or "")
  if type(jarvis) == "table" then
    if type(jarvis.normalize) == "function" then
      local ok, value = pcall(jarvis.normalize, s)
      if ok and type(value) == "string" then return trim(value) end
    end
    if type(jarvis.norm) == "function" then
      local ok, value = pcall(jarvis.norm, s)
      if ok and type(value) == "string" then return trim(value) end
    end
  end
  return trim(s)
end

local function utf8_len(s)
  local len = utf8.len(s)
  if len then return len end
  return #s
end

local function utf8_truncate(s, max_chars)
  s = tostring(s or "")
  local len = utf8.len(s)
  if not len then
    if #s <= max_chars then return s end
    return s:sub(1, max_chars)
  end
  if len <= max_chars then return s end
  local cut = utf8.offset(s, max_chars + 1)
  if not cut then return s end
  return s:sub(1, cut - 1)
end

local function replace_plain(s, needle, replacement)
  if not needle or needle == "" then return s end
  local parts = {}
  local start = 1
  while true do
    local i, j = s:find(needle, start, true)
    if not i then
      parts[#parts + 1] = s:sub(start)
      break
    end
    parts[#parts + 1] = s:sub(start, i - 1)
    parts[#parts + 1] = replacement
    start = j + 1
  end
  return table.concat(parts)
end

local function clean_error(err)
  local e = tostring(err or "")
  e = e:gsub("[\r\n]+stack traceback:.*$", "")
  e = e:gsub("^runtime error:%s*", "")
  if cfg.tg_bot_token ~= "" then
    e = replace_plain(e, cfg.tg_bot_token, "<token>")
  end
  if cfg.api_key ~= "" then
    e = replace_plain(e, cfg.api_key, "<key>")
  end
  e = e:gsub("/bot[^/%s]+", "/bot***")
  e = e:gsub("[%c]+", " ")
  e = e:gsub("%s+", " ")
  e = trim(e)
  if e == "" then e = "неизвестная ошибка" end
  return utf8_truncate(e, 180)
end

local function set_status(text)
  if type(jarvis) == "table" and type(jarvis.status) == "function" then
    pcall(jarvis.status, utf8_truncate(tostring(text or ""), 200))
  end
end

local function encode_json(value)
  if type(jarvis) ~= "table" or type(jarvis.json) ~= "table"
      or type(jarvis.json.encode) ~= "function" then
    return nil
  end
  local ok, text = pcall(jarvis.json.encode, value)
  if ok and type(text) == "string" then return text end
  return nil
end

local function decode_json(text)
  if type(jarvis) ~= "table" or type(jarvis.json) ~= "table"
      or type(jarvis.json.decode) ~= "function" then
    return nil
  end
  local ok, value = pcall(jarvis.json.decode, text)
  if ok and type(value) == "table" then return value end
  return nil
end

local function stringify(value)
  local t = type(value)
  if value == nil then return "" end
  if t == "string" then return value end
  if t == "number" then
    if value ~= value then return "" end
    if value == math.floor(value) then return string.format("%d", math.floor(value)) end
    return tostring(value)
  end
  if t == "boolean" then return value and "true" or "false" end
  if t == "table" then
    local encoded = encode_json(value)
    if encoded then return encoded end
    return tostring(value)
  end
  return tostring(value)
end

local update_status

local function bool_setting(v, default)
  if v == nil then return default end
  return v == true or v == "true"
end

local function apply_settings(settings)
  if type(settings) ~= "table" then
    settings = type(jarvis) == "table" and type(jarvis.settings) == "table" and jarvis.settings or {}
  end
  cfg.enabled_global = bool_setting(settings.enabled_global, true)
  cfg.notify_tg_on_run = bool_setting(settings.notify_tg_on_run, false)
  cfg.macro_morning = bool_setting(settings.macro_morning, true)
  cfg.macro_netcheck = bool_setting(settings.macro_netcheck, true)
  cfg.macro_quick_note = bool_setting(settings.macro_quick_note, true)
  cfg.macro_night = bool_setting(settings.macro_night, true)
  cfg.tg_use_direct = bool_setting(settings.tg_use_direct, false)
  cfg.is_enabled = bool_setting(settings.is_enabled, true)
  cfg.is_strict_stop = bool_setting(settings.is_strict_stop, false)
  cfg.tg_bot_token = trim(settings.tg_bot_token)
  cfg.tg_chat_id = trim(settings.tg_chat_id)
  cfg.api_base_url = trim(settings.api_base_url)
  if cfg.api_base_url == "" then cfg.api_base_url = "https://cheaptoken.ru/v1" end
  cfg.api_key = trim(settings.api_key)
  cfg.api_model = trim(settings.api_model)
  if cfg.api_model == "" then cfg.api_model = "deepseek-chat" end
  cfg.netcheck_url = trim(settings.netcheck_url)
  if cfg.netcheck_url == "" then cfg.netcheck_url = "https://cheaptoken.ru/v1/models" end
  update_status()
end

local function default_macros()
  return {
    {
      id = "morning",
      setting_key = "macro_morning",
      name = "Доброе утро",
      description = "Озвучивает утреннюю сводку и дублирует её в Telegram",
      steps = {
        { type = "say", text = "Доброе утро! Запускаю утреннюю цепочку." },
        { type = "tg", text = "Доброе утро! Утренний макрос YaJarvis отработал успешно." },
      },
    },
    {
      id = "netcheck",
      setting_key = "macro_netcheck",
      name = "Проверка сети",
      description = "Проверяет доступность заданного URL и отправляет статус в Telegram",
      steps = {
        { type = "fetch", url = "{{netcheck_url}}" },
        { type = "tg", text = "Проверка сети: {{last}}", is_contains = "200" },
        { type = "say", text = "Проверка сети завершена, результат отправил в Телеграм." },
      },
    },
    {
      id = "quick_note",
      setting_key = "macro_quick_note",
      name = "Быстрая заметка",
      description = "Отправляет надиктованный текст в Telegram",
      steps = {
        { type = "tg", text = "Заметка: {{input}}" },
        { type = "say", text = "Заметка сохранена в Телеграм." },
      },
    },
    {
      id = "night",
      setting_key = "macro_night",
      name = "Спокойной ночи",
      description = "Вечерний сценарий завершения дня",
      steps = {
        { type = "tg", text = "Спокойной ночи! Дневная сессия закрыта." },
        { type = "say", text = "Спокойной ночи! До завтра." },
      },
    },
  }
end

local function storage_ready()
  return type(jarvis) == "table" and type(jarvis.store) == "table"
    and type(jarvis.store.get) == "function" and type(jarvis.store.set) == "function"
end

local function normalize_steps(raw)
  if type(raw) ~= "table" or #raw == 0 then
    return nil, "steps должен быть непустым массивом"
  end
  if #raw > MAX_STEPS then
    return nil, string.format("шагов %d, максимум %d", #raw, MAX_STEPS)
  end
  local out = {}
  for i = 1, #raw do
    local st = raw[i]
    if type(st) ~= "table" then
      return nil, "шаг " .. i .. ": ожидается объект"
    end
    local t = type(st.type) == "string" and string.lower(trim(st.type)) or ""
    if not VALID_STEP_TYPES[t] then
      return nil, "шаг " .. i .. ": неизвестный тип «" .. tostring(st.type) .. "»"
    end
    local copy = {}
    for k, v in pairs(st) do copy[k] = v end
    copy.type = t
    if t == "fetch" then
      if type(copy.url) ~= "string" or trim(copy.url) == "" then
        return nil, "шаг " .. i .. ": fetch требует url"
      end
    elseif t == "api" then
      if copy.prompt == nil and copy.text == nil and copy.input == nil then
        return nil, "шаг " .. i .. ": api требует prompt"
      end
    elseif t == "plugin" then
      if type(copy.plugin) ~= "string" or trim(copy.plugin) == "" then
        return nil, "шаг " .. i .. ": plugin требует plugin"
      end
      if type(copy.tool) ~= "string" or trim(copy.tool) == "" then
        return nil, "шаг " .. i .. ": plugin требует tool"
      end
      if copy.args ~= nil and type(copy.args) ~= "table" then
        return nil, "шаг " .. i .. ": args должен быть объектом"
      end
    elseif t == "delay" then
      local sec = tonumber(copy.seconds or copy.sec)
      if not sec or sec ~= sec or sec < 0 or sec > MAX_DELAY_SEC then
        return nil, "шаг " .. i .. ": delay требует seconds 0.." .. MAX_DELAY_SEC
      end
      copy.seconds = math.floor(sec)
    elseif t == "tg" then
      if copy.text == nil and copy.message == nil then
        copy.text = "{{last}}"
      end
    end
    out[i] = copy
  end
  return out, nil
end

local function load_custom()
  if not storage_ready() then
    custom_macros = {}
    return
  end
  local ok, stored = pcall(jarvis.store.get, STORE_KEY)
  if not ok or type(stored) ~= "table" then
    custom_macros = {}
    return
  end
  local list = {}
  for _, m in ipairs(stored) do
    if type(m) == "table" and type(m.id) == "string" and type(m.name) == "string"
        and type(m.steps) == "table" then
      list[#list + 1] = {
        id = m.id,
        name = m.name,
        description = tostring(m.description or ""),
        steps = m.steps,
        custom = true,
      }
    end
  end
  custom_macros = list
end

local function save_custom()
  if not storage_ready() then return false, "jarvis.store недоступен" end
  local ok, err = pcall(jarvis.store.set, STORE_KEY, custom_macros)
  if not ok then return false, clean_error(err) end
  return true, nil
end

local function all_macros()
  local list = {}
  for _, m in ipairs(default_macros()) do list[#list + 1] = m end
  for _, m in ipairs(custom_macros) do list[#list + 1] = m end
  return list
end

local function is_macro_enabled(m)
  if not cfg.enabled_global then return false end
  if m.setting_key and cfg[m.setting_key] ~= nil then
    return cfg[m.setting_key] == true
  end
  return true
end

function update_status()
  if not cfg.enabled_global then
    set_status("Макросы: движок выключен")
  else
    set_status(string.format("Макросы: доступно %d", #all_macros()))
  end
end

local function find_macro(query)
  local q = normalize_text(query)
  if q == "" then return nil end
  local list = all_macros()
  for _, m in ipairs(list) do
    if normalize_text(m.id) == q or normalize_text(m.name) == q then return m end
  end
  local best, best_len = nil, 0
  for _, m in ipairs(list) do
    for _, label in ipairs({ normalize_text(m.name), normalize_text(m.id) }) do
      if label ~= "" and #label < #q and q:sub(1, #label) == label
          and q:sub(#label + 1, #label + 1) == " " then
        if #label > best_len then
          best, best_len = m, #label
        end
      end
    end
  end
  if best then return best, trim(q:sub(best_len + 1)) end
  for _, m in ipairs(list) do
    local n = normalize_text(m.name)
    if n ~= "" and q:find(n, 1, true) then return m end
    local id = normalize_text(m.id)
    if id ~= "" and q:find(id, 1, true) then return m end
  end
  return nil
end

local function substitute(str, vars)
  if type(str) ~= "string" then return str end
  return (str:gsub("{{([%w_]+)}}", function(key)
    local v = vars[key]
    if v == nil then return "" end
    return stringify(v)
  end))
end

local function substitute_table(tbl, vars)
  if type(tbl) ~= "table" then return tbl end
  local out = {}
  for k, v in pairs(tbl) do
    if type(v) == "string" then
      out[k] = substitute(v, vars)
    elseif type(v) == "table" then
      out[k] = substitute_table(v, vars)
    else
      out[k] = v
    end
  end
  return out
end

local function describe_net_error(err)
  local e = clean_error(err)
  local low = e:lower()
  if low:find("network_allow", 1, true) or low:find("networkallow", 1, true) then
    return "адрес не разрешён в network_allow"
  end
  if low:find("timeout", 1, true) or low:find("timed out", 1, true)
      or e:find("время", 1, true) then
    return "превышено время ожидания"
  end
  if low:find("certificate", 1, true) or e:find("сертификат", 1, true) then
    return "ошибка TLS-сертификата"
  end
  return e
end

local function telegram_configured()
  if cfg.tg_bot_token == "" or cfg.tg_chat_id == "" then
    return false, "прямая отправка не настроена: нужны tg_bot_token и tg_chat_id"
  end
  local bot_id = cfg.tg_bot_token:match("^(%d+):")
  if bot_id and cfg.tg_chat_id == bot_id then
    return false, "chat_id совпадает с ID бота из токена"
  end
  return true, nil
end

local function telegram_error(status, data)
  local desc = data and type(data.description) == "string" and data.description or ""
  local low = desc:lower()
  local code = data and tonumber(data.error_code) or status or 0
  if code == 401 or status == 401 or low:find("unauthorized", 1, true) then
    return "неверный токен Telegram-бота"
  end
  if low:find("chat not found", 1, true) then return "чат не найден" end
  if low:find("bot was blocked", 1, true) then return "бот заблокирован получателем" end
  if low:find("can't send messages to the bot", 1, true) then
    return "chat_id указывает на самого бота"
  end
  if code == 429 or status == 429 then return "слишком много запросов к Telegram" end
  if desc ~= "" then return "Telegram вернул ошибку: " .. clean_error(desc) end
  return "Telegram вернул HTTP " .. tostring(status or 0)
end

local function send_tg_direct(text)
  local ok_cfg, cfg_err = telegram_configured()
  if not ok_cfg then
    return false, "config", cfg_err
  end
  if type(jarvis) ~= "table" or type(jarvis.fetch) ~= "function" then
    return false, "unavailable", "jarvis.fetch недоступен"
  end
  local payload = encode_json({
    chat_id = cfg.tg_chat_id,
    text = utf8_truncate(text, MAX_TEXT_LEN),
  })
  if not payload then return false, "error", "не удалось собрать JSON для Telegram" end
  local url = TELEGRAM_BASE .. cfg.tg_bot_token .. "/sendMessage"
  local ok, res = pcall(jarvis.fetch, url, {
    method = "POST",
    headers = { ["Content-Type"] = "application/json" },
    body = payload,
    timeout_ms = DEFAULT_TIMEOUT_MS,
  })
  if not ok then
    return false, "network", describe_net_error(res)
  end
  if type(res) ~= "table" then return false, "error", "некорректный ответ Telegram" end
  local status = tonumber(res.status) or 0
  local data = nil
  if type(res.body) == "string" and res.body ~= "" then
    data = decode_json(res.body)
  end
  local success = (res.ok == true or (status >= 200 and status < 300))
    and (not data or data.ok ~= false)
  if success then
    return true, "direct", "отправлено напрямую"
  end
  return false, "telegram", telegram_error(status, data)
end

local function send_tg_via_plugin(text)
  if type(jarvis) ~= "table" or type(jarvis.plugins) ~= "table"
      or type(jarvis.plugins.call) ~= "function" then
    return false, "unavailable", "jarvis.plugins.call недоступен"
  end
  local ok, reply = pcall(jarvis.plugins.call, "tg-sender", "send", { text = text }, {
    timeout_ms = DEFAULT_TIMEOUT_MS,
  })
  if not ok then
    return false, "error", clean_error(reply)
  end
  if type(reply) ~= "table" then
    return false, "error", "некорректный ответ tg-sender"
  end
  if reply.ok ~= true then
    return false, "error", clean_error(reply.error or "ошибка вызова tg-sender")
  end
  if type(reply.result) == "table" and reply.result.ok == false then
    return false, "error", clean_error(reply.result.text or reply.result.error or "tg-sender вернул ошибку")
  end
  return true, "tg-sender", "отправлено через tg-sender"
end

local function send_tg(text)
  local msg = trim(text)
  if msg == "" then return false, "empty", "пустой текст для Telegram" end
  if cfg.tg_use_direct then
    return send_tg_direct(msg)
  end
  local ok, via, info = send_tg_via_plugin(msg)
  if ok then return true, via, info end
  if telegram_configured() then
    local dok, dvia, dinfo = send_tg_direct(msg)
    if dok then return true, dvia, dinfo end
    return false, dvia, info .. "; резерв: " .. dinfo
  end
  return false, via, info
end

local function call_custom_api(prompt)
  if cfg.api_base_url == "" then
    return false, "не задан API Base URL в настройках", nil
  end
  if cfg.api_key == "" then
    return false, "не задан API Key в настройках", nil
  end
  if type(jarvis) ~= "table" or type(jarvis.fetch) ~= "function" then
    return false, "jarvis.fetch недоступен", nil
  end
  local base = cfg.api_base_url:gsub("/+$", "")
  local url = base .. "/chat/completions"
  local payload = encode_json({
    model = cfg.api_model ~= "" and cfg.api_model or "deepseek-chat",
    messages = {
      { role = "user", content = prompt },
    },
  })
  if not payload then return false, "не удалось собрать JSON для API", nil end
  local ok, res = pcall(jarvis.fetch, url, {
    method = "POST",
    headers = {
      ["Content-Type"] = "application/json",
      ["Authorization"] = "Bearer " .. cfg.api_key,
    },
    body = payload,
    timeout_ms = DEFAULT_TIMEOUT_MS,
  })
  if not ok then return false, describe_net_error(res), nil end
  if type(res) ~= "table" then return false, "некорректный ответ API", nil end
  local status = tonumber(res.status) or 0
  local decoded = type(res.body) == "string" and decode_json(res.body) or nil
  if decoded and type(decoded.error) == "table" and type(decoded.error.message) == "string" then
    return false, "API: " .. clean_error(decoded.error.message), status
  end
  if status >= 200 and status < 300 and res.ok ~= false then
    if decoded and type(decoded.choices) == "table" and type(decoded.choices[1]) == "table"
        and type(decoded.choices[1].message) == "table" then
      local content = decoded.choices[1].message.content
      if content ~= nil then return true, tostring(content), status end
    end
    return true, "HTTP " .. tostring(status), status
  end
  return false, "API вернул HTTP " .. tostring(status), status
end

local function condition_matches(step, vars)
  if not cfg.is_enabled then return true, nil end
  local text = tostring(vars.last_text or "")
  local text_low = string.lower(text)
  local code = vars.last_status ~= nil and tostring(vars.last_status) or ""
  if step.is ~= nil and tostring(step.is) ~= "" then
    local expected = trim(tostring(step.is))
    local expected_low = string.lower(expected)
    if trim(text) == expected or text_low == expected_low then return true, nil end
    if code ~= "" and code == expected then return true, nil end
    if (text == "" and code == "") and expected == "" then return true, nil end
    return false, "is: ожидалось «" .. expected .. "», получено «" .. utf8_truncate(text, 80) .. "»"
  end
  if step.is_contains ~= nil and tostring(step.is_contains) ~= "" then
    local needle = string.lower(tostring(step.is_contains))
    if text_low:find(needle, 1, true) or (code ~= "" and code:find(needle, 1, true)) then
      return true, nil
    end
    return false, "is_contains: не найдено «" .. tostring(step.is_contains) .. "»"
  end
  return true, nil
end

local function add_log(logs, line)
  if #logs < MAX_LOG_LINES then
    logs[#logs + 1] = line
  end
end

local function execute_step(step, vars)
  local t = step.type
  if t == "say" then
    local phrase = trim(substitute(step.text or "", vars))
    return { ok = true, text = phrase, speech = phrase }
  end
  if t == "fetch" then
    local url = trim(substitute(step.url or "", vars))
    if url == "" then return { ok = false, error = "fetch: пустой url" } end
    if type(jarvis) ~= "table" or type(jarvis.fetch) ~= "function" then
      return { ok = false, error = "jarvis.fetch недоступен" }
    end
    local method = type(step.method) == "string" and string.upper(trim(step.method)) or "GET"
    local opts = {
      method = method,
      timeout_ms = DEFAULT_TIMEOUT_MS,
    }
    local timeout = tonumber(step.timeout_ms)
    if timeout and timeout >= MIN_TIMEOUT_MS and timeout <= MAX_TIMEOUT_MS then
      opts.timeout_ms = math.floor(timeout)
    end
    if type(step.headers) == "table" then
      opts.headers = substitute_table(step.headers, vars)
    end
    if step.body ~= nil then
      if type(step.body) == "table" then
        opts.body = encode_json(substitute_table(step.body, vars))
      else
        opts.body = substitute(tostring(step.body), vars)
      end
    end
    local ok, res = pcall(jarvis.fetch, url, opts)
    if not ok then
      return {
        ok = false,
        error = "fetch: " .. describe_net_error(res),
        text = "Ошибка запроса к " .. url .. ": " .. describe_net_error(res),
      }
    end
    if type(res) ~= "table" then
      return { ok = false, error = "fetch: некорректный ответ", text = "Ошибка запроса к " .. url }
    end
    local status = tonumber(res.status) or 0
    local summary = "HTTP " .. tostring(status) .. " (" .. url .. ")"
    return {
      ok = status >= 200 and status < 400 and res.ok ~= false,
      status = status,
      body = type(res.body) == "string" and res.body or "",
      text = summary,
      error = status >= 400 and ("HTTP " .. tostring(status)) or nil,
    }
  end
  if t == "api" then
    local raw = step.prompt
    if raw == nil then raw = step.text end
    if raw == nil then raw = "{{input}}" end
    local prompt = substitute(stringify(raw), vars)
    local ok, content, status = call_custom_api(prompt)
    if ok then
      return { ok = true, text = tostring(content or ""), status = status }
    end
    return { ok = false, error = tostring(content or "ошибка API"), text = tostring(content or "ошибка API"), status = status }
  end
  if t == "plugin" then
    local plugin_id = trim(substitute(step.plugin, vars))
    local tool_name = trim(substitute(step.tool, vars))
    if plugin_id == "voice-macros" then
      return { ok = false, error = "plugin: нельзя вызывать собственный плагин", text = "Нельзя вызывать собственный плагин" }
    end
    if type(jarvis) ~= "table" or type(jarvis.plugins) ~= "table"
        or type(jarvis.plugins.call) ~= "function" then
      return { ok = false, error = "jarvis.plugins.call недоступен", text = "Вызов плагинов недоступен" }
    end
    local args = {}
    if step.args ~= nil then
      local rendered = substitute_table(step.args, vars)
      if type(rendered) == "table" then args = rendered end
    end
    local timeout = tonumber(step.timeout_ms)
    if not timeout or timeout < MIN_TIMEOUT_MS or timeout > MAX_TIMEOUT_MS then
      timeout = DEFAULT_TIMEOUT_MS
    end
    local ok, reply = pcall(jarvis.plugins.call, plugin_id, tool_name, args, { timeout_ms = math.floor(timeout) })
    if not ok then
      return { ok = false, error = "plugin: " .. clean_error(reply), text = "Ошибка вызова " .. plugin_id .. "." .. tool_name .. ": " .. clean_error(reply) }
    end
    if type(reply) ~= "table" then
      return { ok = false, error = "plugin: некорректный ответ", text = "Ошибка вызова " .. plugin_id .. "." .. tool_name }
    end
    if reply.ok ~= true then
      local reason = clean_error(reply.error or "ошибка инструмента")
      return { ok = false, error = "plugin: " .. reason, text = "Ошибка вызова " .. plugin_id .. "." .. tool_name .. ": " .. reason }
    end
    local result = reply.result
    if type(result) == "table" and result.ok == false then
      local reason = clean_error(result.text or result.error or "инструмент сообщил об ошибке")
      return { ok = false, error = "plugin: " .. reason, text = "Ошибка вызова " .. plugin_id .. "." .. tool_name .. ": " .. reason }
    end
    local out_text = nil
    if type(result) == "table" and type(result.text) == "string" then
      out_text = result.text
    else
      out_text = stringify(result)
    end
    return { ok = true, result = result, text = out_text }
  end
  if t == "tg" then
    local raw = step.text
    if raw == nil then raw = step.message end
    if raw == nil then raw = "{{last}}" end
    local msg = substitute(stringify(raw), vars)
    local ok, via, info = send_tg(msg)
    if ok then
      return { ok = true, text = info .. ": " .. utf8_truncate(msg, 120), via = via }
    end
    return { ok = false, error = "tg: " .. tostring(info), text = "Не удалось отправить в Telegram: " .. tostring(info) }
  end
  if t == "delay" then
    return { ok = true, delay = step.seconds or 0, text = "" }
  end
  return { ok = false, error = "неизвестный тип шага", text = "Неизвестный тип шага" }
end

local function speak_async(text)
  if type(jarvis) == "table" and type(jarvis.say) == "function" and trim(text) ~= "" then
    pcall(jarvis.say, utf8_truncate(trim(text), 600))
  end
end

local run_from

local function finalize_run(macro, vars, logs, speech_parts, pending)
  local result = {}
  local speech = trim(table.concat(speech_parts, " "))
  result.ok = true
  result.macro = macro.name or macro.id
  result.speech = speech
  result.log = logs
  result.steps_executed = #logs
  result.pending = pending == true
  if not pending then
    local lines = { "Макрос «" .. tostring(result.macro) .. "» выполнен." }
    if speech ~= "" then lines[1] = speech end
    result.text = table.concat(lines, " ")
  else
    if speech ~= "" then
      result.text = speech
    else
      result.text = "Макрос «" .. tostring(result.macro) .. "» продолжается по таймеру."
    end
  end
  if cfg.notify_tg_on_run and not pending then
    send_tg("Макрос: " .. tostring(result.macro) .. "\n" .. table.concat(logs, "\n"))
  end
  return result
end

run_from = function(macro, steps, vars, logs, speech_parts, async_mode)

  local speech_start = #speech_parts
  local i = 1
  while i <= #steps do
    local step = steps[i]
    local allowed, reason = condition_matches(step, vars)
    if not allowed then
      add_log(logs, string.format("%d. [условие] шаг пропущен: %s", i, tostring(reason)))
      if cfg.is_strict_stop then
        add_log(logs, "Цепочка остановлена условием is_strict_stop.")
        if async_mode then
          return finalize_run(macro, vars, logs, speech_parts, false)
        end
        local stopped = finalize_run(macro, vars, logs, speech_parts, false)
        if stopped.speech ~= "" then speak_async(stopped.speech) end
        return stopped
      end
      i = i + 1
    else
      local ok_step, outcome = pcall(execute_step, step, vars)
      if not ok_step then
        outcome = { ok = false, error = clean_error(outcome), text = clean_error(outcome) }
      end

      if step.type == "delay" then
        local sec = tonumber(step.seconds) or 1
        add_log(logs, string.format("%d. [delay] пауза %d сек.", i, sec))
        local rest = {}
        for j = i + 1, #steps do rest[#rest + 1] = steps[j] end
        local scheduled = false
        if #rest > 0 and sec > 0 and type(jarvis) == "table"
            and type(jarvis.timers) == "table" and type(jarvis.timers.after) == "function" then
          local ok_t, _ = pcall(jarvis.timers.after, sec * 1000, function()
            local ok_run, cont = pcall(run_from, macro, rest, vars, logs, speech_parts, true)
            if ok_run and type(cont) == "table" and cont.pending ~= true then
              local new_parts = {}
              for k = speech_start + 1, #speech_parts do new_parts[#new_parts + 1] = speech_parts[k] end
              local new_speech = trim(table.concat(new_parts, " "))
              if new_speech ~= "" then speak_async(new_speech) end
              if cfg.notify_tg_on_run then
                send_tg("Макрос: " .. tostring(macro.name or macro.id) .. "\n" .. table.concat(logs, "\n"))
              end
            end
          end)
          scheduled = ok_t
        end
        if not scheduled and sec > 0 then
          add_log(logs, "Пауза недоступна: таймер не создан, следующие шаги пропущены.")
        end
        if not scheduled or async_mode then
          local done = finalize_run(macro, vars, logs, speech_parts, false)
          if not async_mode and done.speech ~= "" then speak_async(done.speech) end
          return done
        end
        local new_parts = {}
        for k = speech_start + 1, #speech_parts do new_parts[#new_parts + 1] = speech_parts[k] end
        local pre_speech = trim(table.concat(new_parts, " "))
        if pre_speech ~= "" then speak_async(pre_speech) end
        return finalize_run(macro, vars, logs, speech_parts, true)
      end

      if outcome.ok then
        add_log(logs, string.format("%d. [%s] %s", i, step.type,
          utf8_truncate(outcome.text ~= "" and outcome.text or "OK", 200)))
        if step.type == "say" and outcome.speech and outcome.speech ~= "" then
          speech_parts[#speech_parts + 1] = outcome.speech
        end
        if step.type == "fetch" then
          vars.last = outcome.text
          vars.last_text = outcome.text
          vars.last_status = outcome.status
          vars.last_body = outcome.body or ""
          vars.last_ok = outcome.ok
        elseif step.type == "api" then
          vars.last = outcome.text
          vars.last_text = outcome.text
          vars.last_status = outcome.status
          vars.last_ok = true
        else
          vars.last = outcome.result ~= nil and outcome.result or outcome.text
          vars.last_text = outcome.text or ""
          vars.last_ok = true
          vars.last_status = nil
        end
      else
        add_log(logs, string.format("%d. [%s] ошибка: %s", i, step.type,
          utf8_truncate(outcome.error or outcome.text or "ошибка", 200)))
        vars.last = outcome.error or outcome.text or "ошибка"
        vars.last_text = outcome.error or outcome.text or "ошибка"
        vars.last_status = outcome.status
        vars.last_ok = false
        if step.type == "say" and outcome.speech and outcome.speech ~= "" then
          speech_parts[#speech_parts + 1] = outcome.speech
        end
        if step.on_error ~= "continue" and step.on_error ~= false then
          -- Для say/fetch/api/plugin/tg ошибка обычно останавливает цепочку,
          -- если шаг явно не разрешил продолжение.
          if step.on_error == nil and step.type ~= "fetch" and step.type ~= "tg" then
            break
          end
        end
      end
      i = i + 1
    end
  end
  local final = finalize_run(macro, vars, logs, speech_parts, false)
  if not async_mode and final.speech ~= "" then
    speak_async(final.speech)
  end
  return final
end

local function run_chain(macro, input_text)
  if not is_macro_enabled(macro) then
    return {
      ok = false,
      error = "disabled",
      text = "Макрос «" .. tostring(macro.name or macro.id) .. "» выключен в настройках плагина.",
    }
  end
  local steps, err = normalize_steps(macro.steps)
  if not steps then
    return { ok = false, error = "config_error", text = "Макрос настроен с ошибкой: " .. tostring(err) }
  end
  local vars = {
    input = input_text or "",
    last = "",
    last_text = "",
    last_status = "",
    last_ok = "",
    netcheck_url = cfg.netcheck_url,
    macro = macro.name or macro.id,
  }
  local logs = {}
  local speech_parts = {}
  return run_from(macro, steps, vars, logs, speech_parts, false)
end

local function run_macro_tool(args)
  local raw_name = type(args) == "table" and (args.name or args.id or args.macro) or args
  local name = trim(tostring(raw_name or ""))
  if name == "" then
    return { ok = false, error = "invalid", text = "Укажите название или id макроса." }
  end
  local m, rest_input = find_macro(name)
  if not m then
    return { ok = false, error = "not_found", text = "Макрос «" .. name .. "» не найден. Вызови macro_list, чтобы увидеть доступные." }
  end
  local input = type(args) == "table" and args.input or nil
  if input == nil and rest_input and rest_input ~= "" then input = rest_input end
  return run_chain(m, input and tostring(input) or "")
end

local function list_macros_data()
  local items = {}
  for _, m in ipairs(all_macros()) do
    items[#items + 1] = {
      id = m.id,
      name = m.name,
      description = m.description or "",
      enabled = is_macro_enabled(m),
      builtin = m.custom ~= true,
      steps_count = type(m.steps) == "table" and #m.steps or 0,
    }
  end
  local lines = {}
  if #items == 0 then
    lines[#lines + 1] = "Макросы не настроены."
  else
    for _, it in ipairs(items) do
      lines[#lines + 1] = string.format("%s (%s, шагов: %d)%s",
        it.name, it.id, it.steps_count, it.enabled and "" or " — выключен")
    end
  end
  return { ok = true, text = table.concat(lines, "; "), macro_list = items, macros = items }
end

local function create_macro_tool(args)
  if type(args) ~= "table" then
    return { ok = false, error = "invalid", text = "Нужны поля id, name и массив steps." }
  end
  local id = trim(tostring(args.id or ""))
  local name = trim(tostring(args.name or ""))
  if id == "" or name == "" or args.steps == nil then
    return { ok = false, error = "invalid", text = "Нужны поля id, name и массив steps." }
  end
  if not (id:match("^[a-z0-9_]+$") and #id >= 2 and #id <= 32) then
    return { ok = false, error = "invalid", text = "id: латиница в нижнем регистре, цифры и _, 2–32 символа." }
  end
  if #name > 80 then
    return { ok = false, error = "invalid", text = "name длиннее 80 символов." }
  end
  for _, m in ipairs(default_macros()) do
    if m.id == id then
      return { ok = false, error = "builtin", text = "id «" .. id .. "» занят встроенным макросом." }
    end
  end
  local steps, err = normalize_steps(args.steps)
  if not steps then
    return { ok = false, error = "invalid", text = "Ошибка в шагах: " .. tostring(err) }
  end
  local updated = false
  for i, m in ipairs(custom_macros) do
    if m.id == id then
      custom_macros[i] = {
        id = id,
        name = name,
        description = tostring(args.description or ""),
        steps = steps,
        custom = true,
      }
      updated = true
      break
    end
  end
  if not updated then
    if #custom_macros >= 50 then
      return { ok = false, error = "limit", text = "Достигнут лимит 50 пользовательских макросов." }
    end
    custom_macros[#custom_macros + 1] = {
      id = id,
      name = name,
      description = tostring(args.description or ""),
      steps = steps,
      custom = true,
    }
  end
  local saved, save_err = save_custom()
  if not saved then
    return { ok = false, error = "storage_error", text = "Не удалось сохранить макрос: " .. tostring(save_err) }
  end
  update_status()
  return {
    ok = true,
    action = updated and "updated" or "created",
    id = id,
    name = name,
    steps_count = #steps,
    text = (updated and "Макрос обновлён: " or "Макрос создан: ") .. name .. " (" .. id .. ")",
  }
end

local function delete_macro_tool(args)
  local id = ""
  if type(args) == "table" then id = trim(tostring(args.id or args.name or "")) end
  if id == "" then
    return { ok = false, error = "invalid", text = "Укажите id макроса." }
  end
  for _, m in ipairs(default_macros()) do
    if m.id == id then
      return { ok = false, error = "builtin", text = "Встроенный макрос удалить нельзя, его можно выключить в настройках." }
    end
  end
  local found = false
  for i, m in ipairs(custom_macros) do
    if m.id == id then
      table.remove(custom_macros, i)
      found = true
      break
    end
  end
  if not found then
    return { ok = false, error = "not_found", text = "Макрос с id «" .. id .. "» не найден." }
  end
  local saved, save_err = save_custom()
  if not saved then
    return { ok = false, error = "storage_error", text = "Не удалось сохранить удаление: " .. tostring(save_err) }
  end
  update_status()
  return { ok = true, deleted = id, text = "Макрос «" .. id .. "» удалён." }
end

local COMMAND_PREFIXES = {
  "запусти макрос ",
  "выполни макрос ",
  "запусти цепочку ",
  "выполни цепочку ",
  "макрос ",
  "цепочка ",
}

local function try_command(text)
  local normalized = normalize_text(text)
  if normalized == "" then return nil end
  local rest = nil
  for _, prefix in ipairs(COMMAND_PREFIXES) do
    if normalized:sub(1, #prefix) == prefix then
      rest = trim(normalized:sub(#prefix + 1))
      break
    end
  end
  if not rest then
    if normalized == "список макросов" or normalized == "какие макросы"
        or normalized == "покажи макросы" then
      return list_macros_data().text
    end
    return nil
  end
  if rest == "" then
    return "Укажите название макроса. Список: «покажи макросы»."
  end
  local m, tail = find_macro(rest)
  if not m then
    return "Макрос «" .. rest .. "» не найден. Скажите «покажи макросы»."
  end
  local result = run_chain(m, tail or "")
  return result.text or result.error or "Макрос выполнен."
end

local function safe_try_command(text)
  local ok, reply = pcall(try_command, text)
  if not ok then
    return "Не удалось выполнить макрос: " .. clean_error(reply)
  end
  return reply
end

local function plugin_init()
  if init_done then return end
  init_done = true
  apply_settings(type(jarvis) == "table" and jarvis.settings or nil)
  load_custom()
  update_status()
end

local plugin = {
  init = function()
    init_done = false
    plugin_init()
  end,

  configure = function(settings)
    if type(settings) ~= "table" then
      settings = type(jarvis) == "table" and jarvis.settings or nil
    end
    apply_settings(settings)
    if init_done then
      load_custom()
    else
      init_done = true
      load_custom()
    end
    update_status()
  end,

  command = function(text)
    return safe_try_command(text)
  end,

  tools = {
    {
      name = "macro_run",
      description = "Запускает сохранённый макрос (цепочку) по названию или id. Поддерживает шаги say, fetch, api, plugin, tg, delay и условия is / is_contains.",
      parameters = {
        type = "object",
        properties = {
          name = { type = "string", description = "Название или id макроса (например: «доброе утро», morning, netcheck)" },
          input = { type = "string", description = "Необязательный входной текст для макроса (подставляется в {{input}})" },
        },
        required = { "name" },
      },
      handler = function(args)
        local ok, result = pcall(run_macro_tool, args)
        if ok then return result end
        return { ok = false, error = "error", text = "Не удалось запустить макрос: " .. clean_error(result) }
      end,
    },
    {
      name = "macro_create",
      description = "Создаёт или обновляет пользовательский макрос и сохраняет его в локальное хранилище плагина. Шаги: say, fetch, api, plugin, tg, delay; условия: is, is_contains.",
      parameters = {
        type = "object",
        properties = {
          id = { type = "string", description = "Короткий латинский id (a-z, 0-9, _), например work_mode" },
          name = { type = "string", description = "Понятное название, например «Режим работы»" },
          description = { type = "string", description = "Краткое описание макроса" },
          steps = {
            type = "array",
            description = "Массив шагов. Типы: say, fetch, api, tg, plugin, delay. Условия: is, is_contains.",
            items = {
              type = "object",
              properties = {
                type = { type = "string", description = "Тип шага: say, fetch, api, tg, plugin, delay" },
                text = { type = "string", description = "Текст для say или tg" },
                prompt = { type = "string", description = "Запрос для api" },
                url = { type = "string", description = "URL для fetch" },
                plugin = { type = "string", description = "id плагина для plugin" },
                tool = { type = "string", description = "Имя инструмента для plugin" },
                args = { type = "object", description = "Аргументы инструмента для plugin" },
                seconds = { type = "number", description = "Пауза в секундах для delay (0..60)" },
                is = { type = "string", description = "Точное условие на результат прошлого шага или HTTP-статус" },
                is_contains = { type = "string", description = "Условие: прошлый результат содержит подстроку" },
              },
              required = { "type" },
            },
          },
        },
        required = { "id", "name", "steps" },
      },
      handler = function(args)
        local ok, result = pcall(create_macro_tool, args)
        if ok then return result end
        return { ok = false, error = "error", text = "Не удалось сохранить макрос: " .. clean_error(result) }
      end,
    },
    {
      name = "macro_list",
      description = "Показывает список всех доступных макросов, их id, число шагов и статус включения.",
      parameters = { type = "object", properties = {} },
      handler = function()
        local ok, result = pcall(list_macros_data)
        if ok then return result end
        return { ok = false, error = "error", text = "Не удалось прочитать макросы: " .. clean_error(result) }
      end,
    },
    {
      name = "macro_delete",
      description = "Удаляет пользовательский макрос по его id (встроенные макросы удалить нельзя).",
      parameters = {
        type = "object",
        properties = {
          id = { type = "string", description = "id макроса для удаления" },
        },
        required = { "id" },
      },
      handler = function(args)
        local ok, result = pcall(delete_macro_tool, args)
        if ok then return result end
        return { ok = false, error = "error", text = "Не удалось удалить макрос: " .. clean_error(result) }
      end,
    },
  },
}

return plugin
