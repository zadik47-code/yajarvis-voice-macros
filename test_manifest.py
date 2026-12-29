#!/usr/bin/env python3
"""Проверка plugin.json и Lua-пакета «Голосовые макросы и цепочки» под YaJarvis 0.11.8."""
import json
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
VALID_CATEGORIES = {
    "assistant", "home", "media", "info", "productivity",
    "dev", "fun", "system", "other",
}
VALID_ICONS = {
    "puzzle", "shield", "cloud", "wifi", "home", "bolt", "music", "radio",
    "mic", "speaker", "voice", "moon", "heart", "search", "tune", "link",
    "list", "refresh", "play", "done",
}
ALLOWED_PROVIDES = {
    "tools", "commands", "events", "llm", "stt", "local_stt", "tts", "music",
}
ALLOWED_LUA_PERMISSIONS = {
    "commands", "tools", "events", "say", "ask", "transcribe",
    "network", "storage", "timers", "plugins", "spectrum", "udp",
    "station_diagnostics", "dialog",
}
VALID_SETTING_TYPES = {
    "text", "textarea", "password", "bool", "select", "number", "range",
    "table", "repeater", "sequence",
}
OFFICIAL_IDS = {
    "chatgpt", "openai", "gemini", "grok", "elevenlabs", "homeassistant",
    "yandexhome", "smartlife", "xiaomi", "vpn", "youtube", "training", "vosk",
    "yandex-music", "telegram", "weather", "currency", "dice",
}
CORE_TOOLS = {
    "smart_home", "play_music", "music_control", "alice_command",
    "recall_conversation", "edit_memory", "switch_profile", "review_current_wake",
    "home_assistant", "xiaomi_home", "smart_life",
}
EXPECTED_TOOLS = {"macro_run", "macro_create", "macro_list", "macro_delete"}
EXPECTED_SETTINGS = {
    "enabled_global", "notify_tg_on_run", "macro_morning", "macro_netcheck",
    "macro_quick_note", "macro_night", "tg_use_direct", "tg_bot_token",
    "tg_chat_id", "api_base_url", "api_key", "api_model", "netcheck_url",
    "is_enabled", "is_strict_stop", "custom_macros_help",
}
EXPECTED_PERMISSIONS = {
    "commands", "tools", "say", "network", "plugins", "storage", "timers",
}


def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    raise SystemExit(1)


def valid_id(value):
    return isinstance(value, str) and 2 <= len(value) <= 32 and re.fullmatch(
        r"[a-z0-9][a-z0-9-]*", value
    ) is not None


def valid_key(key):
    return isinstance(key, str) and re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", key) is not None


def check_setting_basic(s, depth=0):
    if not isinstance(s, dict):
        fail("элемент settings должен быть объектом")
    key = s.get("key", "")
    if not valid_key(key):
        fail(f"некорректный ключ settings: {key!r}")
    if not str(s.get("label", "")).strip():
        fail(f"settings.{key}: пустой label")
    if "description" in s:
        fail(f"settings.{key}: поле description не из схемы, есть label/hint")
    kind = s.get("type", "")
    if kind not in VALID_SETTING_TYPES:
        fail(f"settings.{key}: неизвестный тип {kind!r}")
    if depth > 0 and kind == "password":
        fail(f"settings.{key}: password внутри коллекций запрещён")
    if kind == "number":
        lo, hi = s.get("min"), s.get("max")
        if lo is None or hi is None or hi <= lo:
            fail(f"settings.{key}: нужны корректные min/max")
        default = s.get("default")
        if not isinstance(default, (int, float)):
            fail(f"settings.{key}: default для number должен быть числом")
        if default < lo or default > hi:
            fail(f"settings.{key}: default вне диапазона min..max")
    if kind in ("table", "repeater", "sequence"):
        if depth >= 3:
            fail(f"settings.{key}: слишком глубокая вложенность коллекций")
        fields = s.get("fields")
        if not isinstance(fields, list) or not fields:
            fail(f"settings.{key}: коллекция должна объявлять непустой fields")
        seen = set()
        for sub in fields:
            check_setting_basic(sub, depth + 1)
            subkey = sub.get("key")
            if subkey in seen:
                fail(f"settings.{key}: повторный ключ поля {subkey!r}")
            seen.add(subkey)


def host_allowed(host, rules):
    host = host.lower()
    for raw in rules:
        rule = raw.strip().lower()
        if rule.startswith("*."):
            if host.endswith(rule[1:]):
                return True
        elif rule == host:
            return True
    return False


def main():
    manifest = json.loads((ROOT / "plugin.json").read_text(encoding="utf-8"))
    main_name = manifest.get("main")
    main_lua = ROOT / main_name if isinstance(main_name, str) else None
    if not main_lua or not main_lua.is_file():
        fail(f"нет файла {main_name!r}")
    if main_lua.stat().st_size > 512 * 1024:
        fail("main.lua больше 512 КБ")

    pid = manifest.get("id")
    if not valid_id(pid) or pid in OFFICIAL_IDS:
        fail(f"некорректный или зарезервированный id {pid!r}")
    if pid != "voice-macros":
        fail(f"ожидается id voice-macros, получено {pid!r}")
    for field in ("name", "version", "description", "author"):
        if not str(manifest.get(field, "")).strip():
            fail(f"пустое поле {field}")
    if manifest.get("author") != "zadik47-code":
        fail(f"author должен быть zadik47-code: {manifest.get('author')!r}")
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(manifest.get("version", ""))):
        fail("version должен быть SemVer")
    if manifest.get("kind") != "lua" or manifest.get("main") != "main.lua":
        fail("ожидается kind=lua и main=main.lua")
    if manifest.get("api") != 1:
        fail("для Lua ожидается api=1")
    if manifest.get("category") not in VALID_CATEGORIES:
        fail(f"некорректная category {manifest.get('category')!r}")
    if manifest.get("icon") not in VALID_ICONS:
        fail(f"некорректная icon {manifest.get('icon')!r}")
    if manifest.get("homepage") != "https://github.com/zadik47-code/yajarvis-voice-macros":
        fail("homepage должен указывать на репозиторий zadik47-code/yajarvis-voice-macros")
    min_core = manifest.get("min_core", "")
    if not re.fullmatch(r"\d+\.\d+\.\d+", min_core) or tuple(
        map(int, min_core.split("."))
    ) > (0, 11, 8) or tuple(map(int, min_core.split("."))) < (0, 11, 2):
        fail(f"min_core {min_core!r} должен быть 0.11.2..0.11.8")

    provides = manifest.get("provides", [])
    if not isinstance(provides, list) or set(provides) != {"commands", "tools"}:
        fail(f"provides должен быть ['commands', 'tools']: {provides!r}")
    if not set(provides) <= ALLOWED_PROVIDES:
        fail(f"неизвестные provides: {provides!r}")
    permissions = manifest.get("permissions", [])
    if not isinstance(permissions, list) or set(permissions) != EXPECTED_PERMISSIONS:
        fail(f"permissions должны быть ровно {sorted(EXPECTED_PERMISSIONS)}: {permissions!r}")
    if len(permissions) != len(EXPECTED_PERMISSIONS):
        fail("permissions не должны содержать повторов")
    extra = set(permissions) - ALLOWED_LUA_PERMISSIONS
    if extra:
        fail(f"неизвестные permissions: {sorted(extra)}")

    network_allow = manifest.get("network_allow", [])
    if not isinstance(network_allow, list) or not network_allow:
        fail("network_allow должен быть непустым списком")
    for rule in network_allow:
        if not isinstance(rule, str) or not re.fullmatch(r"[a-z0-9.*-]+", rule):
            fail(f"некорректное правило network_allow: {rule!r}")
    for required in ("api.telegram.org", "cheaptoken.ru", "*.cheaptoken.ru"):
        if required not in network_allow:
            fail(f"в network_allow нет {required!r}")
    if "entry" in manifest:
        fail("устаревшее поле entry: нужно main")

    settings = manifest.get("settings", [])
    if not isinstance(settings, list) or not settings:
        fail("settings должен быть непустым массивом")
    by_key = {}
    for s in settings:
        check_setting_basic(s)
        key = s.get("key")
        if key in by_key:
            fail(f"повторный ключ settings: {key!r}")
        by_key[key] = s
        if not str(s.get("hint", "")).strip():
            fail(f"settings.{key}: пустой hint")
    if set(by_key) != EXPECTED_SETTINGS:
        fail(f"неожиданный набор настроек: {sorted(set(by_key) ^ EXPECTED_SETTINGS)}")
    for key in ("enabled_global", "notify_tg_on_run", "macro_morning", "macro_netcheck",
                "macro_quick_note", "macro_night", "tg_use_direct", "is_enabled",
                "is_strict_stop"):
        if by_key[key].get("type") != "bool" or not isinstance(by_key[key].get("default"), bool):
            fail(f"{key} должен быть bool с bool default")
    for key in ("tg_bot_token", "api_key"):
        if by_key[key].get("type") != "password":
            fail(f"{key} должен быть password")
    for key in ("tg_chat_id", "api_base_url", "api_model", "netcheck_url", "custom_macros_help"):
        if by_key[key].get("type") != "text":
            fail(f"{key} должен быть text")
    api_url = by_key["api_base_url"].get("default", "")
    m = re.match(r"https://([^/]+)", api_url)
    if not m or not host_allowed(m.group(1), network_allow):
        fail("api_base_url по умолчанию должен быть разрешён в network_allow")
    net_url = by_key["netcheck_url"].get("default", "")
    m = re.match(r"https://([^/]+)", net_url)
    if not m or not host_allowed(m.group(1), network_allow):
        fail("netcheck_url по умолчанию должен быть разрешён в network_allow")

    if manifest.get("tools"):
        fail("в plugin.json не должно быть tools (они объявляются в main.lua)")
    if "title" in manifest:
        fail("поле title не из схемы manifest")

    lua = main_lua.read_text(encoding="utf-8")
    for needle in (
        "jarvis.plugins.call", "jarvis.store.get", "jarvis.store.set",
        "jarvis.json.encode", "jarvis.json.decode", "jarvis.fetch",
        "jarvis.say", "jarvis.timers.after",
        "tools =", "handler = function", "command = function",
        "init = function", "configure = function",
        "macro_run", "macro_create", "macro_list", "macro_delete",
        "is_contains",
    ):
        if needle not in lua:
            fail(f"в main.lua нет {needle}")
    for call_name in ("jarvis.plugins.call", "jarvis.store.get", "jarvis.store.set",
                      "jarvis.json.decode", "jarvis.json.encode", "jarvis.fetch",
                      "jarvis.say", "jarvis.timers.after"):
        if f"pcall({call_name}" not in lua:
            fail(f"{call_name} не найден внутри pcall")
        direct_re = re.compile(re.escape(call_name) + r"\s*\(")
        for raw_line in lua.splitlines():
            line = raw_line.strip()
            if line.startswith("--"):
                continue
            if direct_re.search(line) and f"pcall({call_name}" not in line:
                fail(f"{call_name} вызван без pcall: {line}")
    lua_code = "\n".join(line for line in lua.splitlines() if not line.strip().startswith("--"))
    forbidden_patterns = (
        r"(?<![A-Za-z0-9_])os\.",
        r"(?<![A-Za-z0-9_])io\.",
        r"(?<![A-Za-z0-9_])require\s*\(",
        r"(?<![A-Za-z0-9_])dofile\s*\(",
        r"(?<![A-Za-z0-9_])loadfile\s*\(",
        r"(?<![A-Za-z0-9_])load\s*\(",
        r"(?<![A-Za-z0-9_])collectgarbage\b",
        r"(?<![A-Za-z0-9_])package\.",
        r"(?<![A-Za-z0-9_])debug\.",
        r"(?<![A-Za-z0-9_])coroutine\b",
    )
    for pattern in forbidden_patterns:
        if re.search(pattern, lua_code):
            fail(f"в main.lua найдено запрещённое: {pattern}")
    for tool_name in re.findall(r'name\s*=\s*"([^"]+)"', lua):
        if tool_name in CORE_TOOLS:
            fail(f"инструмент {tool_name!r} конфликтует с CORE_TOOLS")
    found_tools = set(re.findall(r'^\s*name = "((?:macro_)[a-z_]+)"', lua, re.MULTILINE))
    if found_tools != EXPECTED_TOOLS:
        fail("в main.lua должны быть инструменты: " + ", ".join(sorted(EXPECTED_TOOLS)))
    hosts = set(re.findall(r"https?://([A-Za-z0-9.-]+)", lua))
    for host in hosts:
        if not host_allowed(host, network_allow):
            fail(f"хост {host!r} из main.lua не разрешён в network_allow")

    zip_path = ROOT / "jarvis-plugin.zip"
    if zip_path.exists():
        with zipfile.ZipFile(zip_path) as z:
            names = z.namelist()
            if sorted(names) != ["main.lua", "plugin.json"]:
                fail(f"в ZIP должны быть только plugin.json и main.lua в корне: {names}")
            if z.read("main.lua") != main_lua.read_bytes():
                fail("main.lua в ZIP не совпадает с исходником")
            if z.read("plugin.json") != (ROOT / "plugin.json").read_bytes():
                fail("plugin.json в ZIP не совпадает с исходником")
            if any("/" in n for n in names):
                fail("в ZIP не должно быть вложенных папок")

    print("MANIFEST TESTS PASSED")
    print(f"id={pid} version={manifest['version']} min_core={min_core} permissions={permissions}")
    print(f"provides={provides} settings={sorted(by_key)} tools={sorted(EXPECTED_TOOLS)}")


if __name__ == "__main__":
    main()
