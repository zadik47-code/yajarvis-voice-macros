-- Локальные тесты «Голосовых макросов» с mock-рантаймом jarvis (без сети).

local cyr_upper = {
  "А","Б","В","Г","Д","Е","Ё","Ж","З","И","Й","К","Л","М","Н","О","П",
  "Р","С","Т","У","Ф","Х","Ц","Ч","Ш","Щ","Ъ","Ы","Ь","Э","Ю","Я",
}
local cyr_lower = {
  "а","б","в","г","д","е","ё","ж","з","и","й","к","л","м","н","о","п",
  "р","с","т","у","ф","х","ц","ч","ш","щ","ъ","ы","ь","э","ю","я",
}

local function lower_cyr(s)
  for i = 1, #cyr_upper do
    s = s:gsub(cyr_upper[i], cyr_lower[i])
  end
  return s
end

local function mock_norm(s)
  s = lower_cyr(tostring(s or ""))
  s = s:gsub("ё", "е")
  s = s:gsub("[%p%c]", " ")
  s = s:gsub("%s+", " ")
  s = s:gsub("^%s+", ""):gsub("%s+$", "")
  return s
end

local function json_escape(s)
  return (tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n")
    :gsub("\r", "\\r"):gsub("\t", "\\t"))
end

local function json_encode(v)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return v and "true" or "false" end
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    if math.type(v) == "integer" or v % 1 == 0 then return string.format("%d", math.floor(v)) end
    return string.format("%.17g", v)
  end
  if t == "string" then return '"' .. json_escape(v) .. '"' end
  if t == "table" then
    local count, max_i, all_array = 0, 0, true
    for k in pairs(v) do
      count = count + 1
      if type(k) == "number" and k >= 1 and k % 1 == 0 then
        if k > max_i then max_i = k end
      else
        all_array = false
      end
    end
    if count > 0 and all_array and max_i == count then
      local items = {}
      for i = 1, count do items[i] = json_encode(v[i]) end
      return "[" .. table.concat(items, ",") .. "]"
    end
    local items = {}
    for k, val in pairs(v) do
      items[#items + 1] = json_encode(tostring(k)) .. ":" .. json_encode(val)
    end
    return "{" .. table.concat(items, ",") .. "}"
  end
  error("cannot encode " .. t)
end

local function json_decode(text)
  local pos = 1
  local function skip()
    local s = text:find("[^ \t\r\n]", pos)
    if s then pos = s else pos = #text + 1 end
  end
  local parse_value
  local function parse_string()
    pos = pos + 1
    local out = {}
    while true do
      local c = text:sub(pos, pos)
      if c == "" then error("unterminated string") end
      if c == '"' then pos = pos + 1; break end
      if c == "\\" then
        local n = text:sub(pos + 1, pos + 1)
        if n == "u" then
          local cp = tonumber(text:sub(pos + 2, pos + 5), 16) or 0
          if cp >= 0xD800 and cp <= 0xDBFF and text:sub(pos + 6, pos + 7) == "\\u" then
            local cp2 = tonumber(text:sub(pos + 8, pos + 11), 16)
            if cp2 and cp2 >= 0xDC00 and cp2 <= 0xDFFF then
              cp = 0x10000 + (cp - 0xD800) * 0x400 + (cp2 - 0xDC00)
              pos = pos + 6
            end
          end
          out[#out + 1] = utf8.char(cp)
          pos = pos + 6
        else
          local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", ["b"] = "\b", ["f"] = "\f", ["n"] = "\n", ["r"] = "\r", ["t"] = "\t" }
          out[#out + 1] = map[n] or n
          pos = pos + 2
        end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
    return table.concat(out)
  end
  local function parse_array_or_object(close)
    pos = pos + 1
    local result = {}
    skip()
    if text:sub(pos, pos) == close then pos = pos + 1; return result end
    while true do
      skip()
      local key
      if close == "}" then
        key = parse_string()
        skip()
        if text:sub(pos, pos) ~= ":" then error("expected colon") end
        pos = pos + 1
      end
      local val = parse_value()
      if key ~= nil then result[key] = val else result[#result + 1] = val end
      skip()
      local d = text:sub(pos, pos)
      if d == "," then pos = pos + 1
      elseif d == close then pos = pos + 1; break
      else error("expected comma or " .. close) end
    end
    return result
  end
  parse_value = function()
    skip()
    local c = text:sub(pos, pos)
    if c == '"' then return parse_string() end
    if c == "{" then return parse_array_or_object("}") end
    if c == "[" then return parse_array_or_object("]") end
    if text:sub(pos, pos + 3) == "true" then pos = pos + 4; return true end
    if text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false end
    if text:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil end
    local num = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
    if num and num ~= "" then pos = pos + #num; return tonumber(num) end
    error("bad json at " .. tostring(pos))
  end
  local value = parse_value()
  skip()
  if pos <= #text then error("trailing json") end
  return value
end

local function clone(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, val in pairs(v) do out[k] = clone(val) end
  return out
end

local state

local function call_tool(name, args)
  for _, t in ipairs(state.plugin.tools) do
    if t.name == name then
      return t.handler(args or {})
    end
  end
  error("нет инструмента " .. tostring(name))
end

local function assert_eq(a, b, msg)
  if a ~= b then
    error(string.format("FAIL %s: ожидалось %s, получено %s", tostring(msg), tostring(b), tostring(a)), 2)
  end
end

local function contains(hay, needle, msg)
  if type(hay) ~= "string" or not hay:find(needle, 1, true) then
    error(string.format("FAIL %s: «%s» не содержит «%s»", tostring(msg), tostring(hay), tostring(needle)), 2)
  end
end

local function reset_env(opts)
  opts = opts or {}
  local settings = {
    enabled_global = true,
    notify_tg_on_run = false,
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
  for k, v in pairs(opts.settings or {}) do settings[k] = v end

  state = {
    store = clone(opts.store or {}),
    fetch_calls = {},
    fetch_handler = opts.fetch_handler or function(url, o)
      if o.method == "HEAD" then return { ok = true, status = 200, body = "" } end
      return { ok = true, status = 200, body = '{"choices":[{"message":{"content":"ответ API"}}]}' }
    end,
    plugin_handler = opts.plugin_handler or function(id, tool, args)
      if id == "tg-sender" and tool == "send" then
        return { ok = true, result = { ok = true, text = "Отправил в Telegram." }, ms = 50 }
      end
      return { ok = false, error = "нет плагина " .. tostring(id), code = "not_found" }
    end,
    says = {},
    timers = {},
  }

  local jarvis_table = {
    settings = settings,
    now = function() return 1798497000000 end,
    norm = mock_norm,
    normalize = function(s)
      local t = mock_norm(s)
      for _, wake in ipairs({ "джарвис", "jarvis", "алиса" }) do
        if t:sub(1, #wake + 1) == wake .. " " then
          t = t:sub(#wake + 2)
          break
        end
      end
      return t
    end,
    say = function(text)
      state.says[#state.says + 1] = text
    end,
    json = { encode = json_encode, decode = json_decode },
    store = {
      get = function(key)
        if state.fail_store_get then error("store read failed") end
        return clone(state.store[key])
      end,
      set = function(key, value)
        if state.fail_store_set then error("store write failed") end
        state.store[key] = clone(value)
      end,
    },
    fetch = function(url, o)
      o = o or {}
      state.fetch_calls[#state.fetch_calls + 1] = { url = url, opts = o }
      local res = state.fetch_handler(url, o)
      if type(res) == "table" and res.__throw then error(res.__throw) end
      return res
    end,
    plugins = {
      call = function(id, tool, args, o)
        local res = state.plugin_handler(id, tool, args, o)
        if type(res) == "table" and res.__throw then error(res.__throw) end
        return res
      end,
      list = function() return { { id = "tg-sender", name = "Telegram", tools = { { name = "send" } } } } end,
    },
    timers = {
      after = function(ms, fn)
        local id = #state.timers + 1
        state.timers[id] = { ms = ms, fn = fn }
        return id
      end,
      every = function(ms, fn) return 1 end,
      cancel = function(id) return true end,
    },
    status = function(s) state.status = s end,
    log = function(s) state.log = s end,
    info = { timezone = "Europe/Moscow", city = "Заречный" },
  }
  _G.jarvis = jarvis_table
  state.plugin = dofile(opts.path or "main.lua")
  state.plugin.init()
end

local function run_timers()
  while #state.timers > 0 do
    local t = table.remove(state.timers, 1)
    t.fn()
  end
end

reset_env()
assert_eq(call_tool("macro_list", {}).ok, true, "macro_list ok")
assert_eq(#call_tool("macro_list", {}).macros, 4, "4 встроенных макроса")
print("OK init/list")

-- 1. Встроенный macroc «Доброе утро»
reset_env({ settings = { tg_use_direct = true, tg_bot_token = "123456:ABC", tg_chat_id = "999" } })
local r = call_tool("macro_run", { name = "доброе утро" })
assert_eq(r.ok, true, "morning ok")
contains(r.speech, "Доброе утро", "morning speech")
contains(r.text, "Доброе утро", "morning text")
assert_eq(#state.says, 1, "say вызван через jarvis.say")
assert_eq(#state.fetch_calls, 1, "tg direct fetch вызван")
contains(state.fetch_calls[1].url, "api.telegram.org/bot123456:ABC/sendMessage", "telegram url")
local payload = json_decode(state.fetch_calls[1].opts.body)
assert_eq(payload.chat_id, "999", "chat_id в payload")
contains(payload.text, "Доброе утро", "текст в payload")
print("OK morning direct")

-- 2. tg через tg-sender
reset_env()
r = call_tool("macro_run", { name = "morning" })
assert_eq(r.ok, true, "morning via plugin ok")
assert_eq(#state.fetch_calls, 0, "fetch не нужен для tg-sender")
contains(r.log[2], "tg-sender", "лог содержит tg-sender")
print("OK tg-sender")

-- 3. Условие is_contains + fetch
reset_env()
r = call_tool("macro_run", { name = "netcheck" })
assert_eq(r.ok, true, "netcheck ok")
assert_eq(state.fetch_calls[1].url, "https://cheaptoken.ru/v1/models", "netcheck url подставлен")
contains(r.log[2], "Проверка сети: HTTP 200", "условие прошло, tg-шаг выполнен")
contains(r.speech, "Проверка сети завершена", "say выполнен")
print("OK netcheck")

-- 4. Условие не выполняется -> шаг пропущен
reset_env({ fetch_handler = function() return { ok = false, status = 503, body = "err" } end })
r = call_tool("macro_run", { name = "netcheck" })
assert_eq(r.ok, true, "netcheck 503 ok")
contains(r.log[2], "шаг пропущен", "шаг пропущен по is_contains")
contains(r.log[2], "is_contains", "причина is_contains")
assert_eq(#state.fetch_calls, 1, "только fetch")
print("OK is_contains skip")

-- 5. is_strict_stop
reset_env({
  settings = { is_strict_stop = true },
  fetch_handler = function() return { ok = false, status = 503, body = "err" } end,
})
r = call_tool("macro_run", { name = "netcheck" })
assert_eq(r.ok, true, "netcheck strict ok")
contains(table.concat(r.log, " "), "остановлена", "цепочка остановлена")
assert_eq(#state.says, 0, "say не выполнен")
print("OK is_strict_stop")

-- 6. is точное совпадение
reset_env({
  store = {
    macros_v1 = {
      {
        id = "is_test",
        name = "Тест is",
        steps = {
          { type = "fetch", url = "https://example.com/" },
          { type = "say", text = "статус 200", is = "200" },
          { type = "say", text = "статус 404", is = "404" },
        },
      },
    },
  },
})
r = call_tool("macro_run", { name = "Тест is" })
assert_eq(r.ok, true, "is test ok")
assert_eq(#state.says, 1, "один say прошёл")
contains(state.says[1], "статус 200", "is по HTTP-статусу")
print("OK is exact")

-- 7. plugin шаг + шаблоны args
reset_env({
  settings = { tg_use_direct = false },
  plugin_handler = function(id, tool, args)
    if id == "echo" then return { ok = true, result = { text = "эхо: " .. tostring(args.text) } } end
    return { ok = true, result = { ok = true, text = "ok" }, ms = 10 }
  end,
})
local created = call_tool("macro_create", {
  id = "test_plugin",
  name = "Плагин-тест",
  steps = {
    { type = "plugin", plugin = "echo", tool = "ping", args = { text = "привет {{input}}" } },
    { type = "say", text = "{{last}}" },
  },
})
assert_eq(created.ok, true, "macro_create ok")
assert_eq(created.action, "created", "action created")
r = call_tool("macro_run", { name = "test_plugin", input = "мир" })
assert_eq(r.ok, true, "plugin macro ok")
contains(r.speech, "эхо: привет мир", "шаблон input и last")
assert_eq(state.store.macros_v1[1].id, "test_plugin", "макрос сохранён в store")
print("OK plugin step/create")

-- 8. api шаг
reset_env({ settings = { api_key = "sk-test" } })
local call = call_tool("macro_create", {
  id = "api_test",
  name = "API-тест",
  steps = { { type = "api", prompt = "Скажи привет" } },
})
assert_eq(call.ok, true, "api macro create")
r = call_tool("macro_run", { name = "api_test" })
assert_eq(r.ok, true, "api macro run")
contains(r.log[1], "ответ API", "api результат в логе")
assert_eq(state.fetch_calls[1].url, "https://cheaptoken.ru/v1/chat/completions", "api url")
assert_eq(state.fetch_calls[1].opts.headers["Authorization"], "Bearer sk-test", "api auth header")
print("OK api step")

-- 9. delay через timers.after
reset_env()
call_tool("macro_create", {
  id = "delay_test",
  name = "Пауза",
  steps = {
    { type = "say", text = "до" },
    { type = "delay", seconds = 2 },
    { type = "say", text = "после" },
  },
})
r = call_tool("macro_run", { name = "delay_test" })
assert_eq(r.ok, true, "delay macro ok")
assert_eq(r.pending, true, "pending=true")
assert_eq(#state.timers, 1, "таймер создан")
assert_eq(state.timers[1].ms, 2000, "задержка 2000 мс")
assert_eq(#state.says, 1, "первый say выполнен сразу")
run_timers()
assert_eq(#state.says, 2, "второй say выполнен по таймеру")
contains(state.says[2], "после", "текст второго say")
print("OK delay timer")

-- 10. tg прямая ошибка + резерв
reset_env({
  settings = { tg_use_direct = true, tg_bot_token = "123:ABC", tg_chat_id = "777" },
  fetch_handler = function() return { ok = false, status = 400, body = '{"ok":false,"error_code":400,"description":"chat not found"}' } end,
})
call_tool("macro_create", { id = "tg_err", name = "TG ошибка", steps = { { type = "tg", text = "тест" } } })
r = call_tool("macro_run", { name = "tg_err" })
assert_eq(r.ok, true, "tg ошибка не валит весь макрос")
contains(r.log[1], "чат не найден", "ошибка Telegram описана")
print("OK tg error")

-- 11. Через tg-sender ошибка -> резерв direct
reset_env({
  settings = { tg_use_direct = false, tg_bot_token = "123:ABC", tg_chat_id = "777" },
  plugin_handler = function() return { ok = false, error = "нет плагина", code = "not_found" } end,
})
call_tool("macro_create", { id = "tg_fallback", name = "TG резерв", steps = { { type = "tg", text = "резерв" } } })
r = call_tool("macro_run", { name = "tg_fallback" })
assert_eq(r.ok, true, "reserve ok")
assert_eq(#state.fetch_calls, 1, "резервный direct fetch вызван")
contains(r.log[1], "напрямую", "лог резервной отправки")
print("OK tg fallback")

-- 12. macro_list / macro_delete / границы
reset_env()
local c = call_tool("macro_create", { id = "temp_x", name = "Временный", steps = { { type = "say", text = "x" } } })
assert_eq(c.ok, true, "create temp")
local l = call_tool("macro_list", {})
assert_eq(#l.macros, 5, "5 макросов после создания")
local d = call_tool("macro_delete", { id = "temp_x" })
assert_eq(d.ok, true, "delete temp")
local d2 = call_tool("macro_delete", { id = "temp_x" })
assert_eq(d2.ok, false, "повторное удаление")
assert_eq(d2.error, "not_found", "код not_found")
assert_eq(call_tool("macro_delete", { id = "morning" }).error, "builtin", "встроенный не удалить")
assert_eq(call_tool("macro_create", { id = "Bad Id", name = "x", steps = { { type = "say", text = "x" } } }).error, "invalid", "плохой id")
assert_eq(call_tool("macro_create", { id = "ok_id", name = "x", steps = {} }).error, "invalid", "пустые шаги")
assert_eq(call_tool("macro_create", { id = "ok_id", name = "x", steps = { { type = "unknown" } } }).error, "invalid", "неизвестный шаг")
assert_eq(call_tool("macro_create", { id = "ok_id", name = "x", steps = { { type = "delay", seconds = 100 } } }).error, "invalid", "слишком длинная пауза")
print("OK create/list/delete validation")

-- 13. Выключенный макрос и глобальный рубильник
reset_env({ settings = { macro_morning = false } })
r = call_tool("macro_run", { name = "morning" })
assert_eq(r.ok, false, "выключенный макрос")
assert_eq(r.error, "disabled", "код disabled")
reset_env({ settings = { enabled_global = false } })
r = call_tool("macro_run", { name = "morning" })
assert_eq(r.ok, false, "глобально выключено")
print("OK disabled")

-- 14. Голосовые команды
reset_env()
local cmds = state.plugin.command
local reply = cmds("запусти макрос доброе утро")
contains(reply, "Доброе утро", "голосовой запуск макроса")
local reply2 = cmds("покажи макросы")
contains(reply2, "Доброе утро", "голосовой список")
local reply3 = cmds("доброе утро")
assert_eq(reply3, nil, "обычная фраза не перехватывается")
local reply4 = cmds("запусти макрос нет такого")
contains(reply4, "не найден", "неизвестный макрос")
print("OK commands")

-- 15. notify_tg_on_run
reset_env({ settings = { notify_tg_on_run = true, macro_night = true } })
r = call_tool("macro_run", { name = "night" })
assert_eq(r.ok, true, "night ok")
assert_eq(#state.fetch_calls, 0, "tg-sender использован")
contains(r.log[1], "tg-sender", "tg-sender лог")
print("OK notify")

print("ALL VOICE-MACROS TESTS PASSED")
