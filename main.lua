-- PdfTranslate for Xournal++ 1.3.x
--
-- Adds a "译" button to the PDF text selection floating toolbox (the small
-- popup with Copy / Highlight / Underline / Strikethrough / Toggle selection).
-- Clicking it:
--   1. copies the selected PDF text (by triggering the popup's own Copy button),
--   2. translates it with MyMemory (free) or an OpenAI-compatible LLM,
--   3. inserts the translation below the selected text, or shows a preview
--      first (configurable), with custom font / size / colour.
--
-- Settings and the built-in help panel are available from the plugin's single
-- menu entry (`PdfTranslate: Settings & Help...`). Saving writes the local
-- `preferences.lua` next to this file. `config.lua` (see config.example.lua) is
-- still read as a lower-priority hand-written layer. Both files are ignored by
-- git because they may contain an API key.

-- LuaGObject typelib tables, filled in initUi().
local Gio, Gtk, Gdk, GLib

local M = {
    _version = "0.3.2",
    _language = nil,
    _grid = nil,
    _translateButton = nil,
    _copyButton = nil,
    _canvas = nil,
    _selectionRect = nil, -- last dragged selection in canvas coordinates
    _pendingPress = nil,
    _busy = false,
    _lastError = nil,
    _configPath = nil,
    _preferencesPath = nil,
    _window = nil,
    _settingsDialog = nil,
    _previewDialog = nil,
    _injected = false,
    _started = false,
}

-- ===== Default configuration =====

local DEFAULT_CONFIG = {
    provider = "mymemory", -- "mymemory" | "llm"
    langpair = "auto", -- "auto" or e.g. "en|zh-CN"
    targetLang = "zh-CN",

    -- OpenAI-compatible LLM endpoint (used when provider == "llm").
    llmBaseUrl = "https://api.deepseek.com/v1",
    llmModel = "deepseek-flash",
    llmApiKey = "",
    llmTimeoutSec = 60,
    llmMaxInputChars = 12000,

    -- Insertion behaviour.
    autoInsert = true,       -- false = show a preview first and let the user decide
    positionMode = "below",  -- "below" = below the selection | "pageLeft" = page left margin
    pageMarginLeft = 28,     -- left margin used by positionMode == "pageLeft"

    -- Style. Empty fontName / fontSize 0 / nil color follow automatic mode:
    -- the translation font size and gap are estimated from the selected text.
    fontName = "", -- "" = automatic (CJK font for Chinese output, else Text tool font)
    fontSize = 0,  -- 0 = auto-fit to the selection; > 0 = manual size
    color = nil,   -- nil = use the text tool color, otherwise 0xRRGGBB
    autoFontScale = 0.85, -- auto translation size as a fraction of the estimated source font
    gap = 10,      -- manual-mode page units between the selected text and translation
    rightMargin = 28, -- page units kept free on the right when wrapping
    lineHeightFactor = 1.35,
    timeoutSec = 10,
    maxChunkBytes = 450,
    curlPath = "C:////Windows////System32////curl.exe",
}

local PREFERENCE_KEYS = {
    "provider", "targetLang", "langpair",
    "llmBaseUrl", "llmModel", "llmApiKey", "llmTimeoutSec", "llmMaxInputChars",
    "autoInsert", "positionMode", "pageMarginLeft", "gap", "rightMargin",
    "fontName", "fontSize", "color", "lineHeightFactor",
}

local function shallowCopy(src)
    local out = {}
    for k, v in pairs(src) do
        out[k] = v
    end
    return out
end

local CONFIG = shallowCopy(DEFAULT_CONFIG)

local function pluginDir()
    local info = debug and debug.getinfo and debug.getinfo(1, "S")
    local source = info and info.source or ""
    if type(source) ~= "string" or source:sub(1, 1) ~= "@" then
        return nil
    end
    local path = source:sub(2)
    return path:match("^(.*)[/\\][^/\\]*$")
end

local function loadLuaTable(path)
    local file = io.open(path, "r")
    if not file then
        return nil
    end
    file:close()
    local chunk = loadfile(path)
    if not chunk then
        return nil
    end
    local ok, value = pcall(chunk)
    if ok and type(value) == "table" then
        return value
    end
    return nil
end

local function loadConfig()
    local dir = pluginDir()
    if not dir then
        return
    end
    -- Layer order: defaults -> config.lua (hand-written) -> preferences.lua
    -- (written by the settings dialog, higher priority).
    M._configPath = dir .. "/config.lua"
    local user = loadLuaTable(M._configPath)
    if user then
        for k, v in pairs(user) do
            CONFIG[k] = v
        end
    end
    M._preferencesPath = dir .. "/preferences.lua"
    local prefs = loadLuaTable(M._preferencesPath)
    if prefs then
        for k, v in pairs(prefs) do
            CONFIG[k] = v
        end
        -- color has no on-disk representation when it follows the Text tool,
        -- so an omitted value must clear a colour coming from config.lua.
        CONFIG.color = prefs.color
    end
end

local function luaLiteralValue(value)
    local kind = type(value)
    if kind == "string" then
        return string.format("%q", value)
    elseif kind == "number" then
        if math.type and math.type(value) == "integer" then
            return string.format("%d", value)
        end
        return tostring(value)
    elseif kind == "boolean" then
        return value and "true" or "false"
    end
    return "nil"
end

-- Persist only the settings managed by the settings dialog. config.lua is
-- never rewritten, so hand-written comments and extra options survive.
local function savePreferences(overrides)
    local path = M._preferencesPath
    if not path then
        return false, "preferences path unavailable"
    end
    local lines = {
        "-- Generated by the PdfTranslate settings dialog.",
        "-- This file is local only (ignored by git). It may contain an API key.",
        "return {",
    }
    for _, key in ipairs(PREFERENCE_KEYS) do
        local value
        if overrides ~= nil then
            value = overrides[key]
        else
            value = CONFIG[key]
        end
        if value ~= nil then
            lines[#lines + 1] = string.format("    %s = %s,", key, luaLiteralValue(value))
        end
    end
    lines[#lines + 1] = "}"
    local file, err = io.open(path, "w")
    if not file then
        return false, tostring(err)
    end
    file:write(table.concat(lines, "\n") .. "\n")
    file:close()
    return true, nil
end

-- ===== Localization (follows Xournal++ UI language) =====
-- Chinese UI -> Chinese strings, everything else -> English strings.

local function isRealLocale(value)
    if type(value) ~= "string" then
        return false
    end
    local first = value:match("^([^:]+)") or ""
    first = first:gsub("^%s+", ""):gsub("%s+$", "")
    if first == "" or first == "C" or first == "POSIX" or first:match("^C%.") then
        return false
    end
    return first
end

local function settingsPathCandidates()
    local candidates = {}
    local function add(root, suffix)
        if type(root) == "string" and root ~= "" then
            candidates[#candidates + 1] = root .. suffix
        end
    end
    add(os.getenv("XDG_CONFIG_HOME"), "/xournalpp/settings.xml")
    add(os.getenv("LOCALAPPDATA"), "/xournalpp/settings.xml")
    add(os.getenv("APPDATA"), "/xournalpp/settings.xml")
    local home = os.getenv("HOME") or os.getenv("USERPROFILE")
    if type(home) == "string" and home ~= "" then
        candidates[#candidates + 1] = home .. "/.config/xournalpp/settings.xml"
    end
    return candidates
end

local function readFile(path)
    local file = io.open(path, "r")
    if not file then
        return nil
    end
    local content = file:read("*a")
    file:close()
    return content
end

local function detectLanguage()
    local locale = nil
    for _, path in ipairs(settingsPathCandidates()) do
        local content = readFile(path)
        if content then
            local value = content:match('<property%s+name="preferredLocale"[^>]-value="([^"]*)"')
            if value and value ~= "" then
                locale = value
                break
            end
        end
    end
    if not isRealLocale(locale) then
        for _, name in ipairs({ "LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG" }) do
            local value = os.getenv(name)
            if isRealLocale(value) then
                locale = value
                break
            end
        end
    end
    if not isRealLocale(locale) then
        local okLgi, lgi = pcall(require, "LuaGObject")
        if okLgi and type(lgi) == "table" then
            local okG, GLib = pcall(lgi.require, "GLib", "2.0")
            if okG and GLib and GLib.get_language_names ~= nil then
                local okN, names = pcall(GLib.get_language_names)
                if okN and type(names) == "table" then
                    for _, value in ipairs(names) do
                        if isRealLocale(value) then
                            locale = value
                            break
                        end
                    end
                end
            end
        end
    end
    if type(locale) == "string" then
        local first = locale:match("^([^:]+)") or locale
        first = first:gsub("^%s+", ""):gsub("%s+$", "")
        if first:lower():sub(1, 2) == "zh" then
            return "zh"
        end
    end
    return "en"
end

local STRINGS = {
    zh = {
        menuSettings = "PdfTranslate：设置与说明…",
        buttonLabel = "译",
        buttonTooltip = "翻译选中文本（PdfTranslate）",
        ok = "好的",
        cancel = "取消",
        save = "保存",
        saveFailed = "保存设置失败：",
        helpTitle = "PdfTranslate 使用说明",
        helpBody = table.concat({
            "PdfTranslate 使用说明",
            "",
            "1. 用「选择线性 PDF 文本」工具（装 ExcalidrawKeys 时按 W）在 PDF 背景上拖选文字，直到出现小浮窗。",
            "2. 点击小浮窗里新增的「译」按钮。",
            "3. 默认稍等片刻，译文会插入到所选文字正下方，并自动切换到「选择对象」工具、选中刚插入的译文，方便直接拖动或调整；关闭「自动插入」时会先弹出预览，由你选择插入、复制或关闭。",
            "",
            "翻译服务：",
            "· 在菜单「PdfTranslate：设置与说明…」里切换「MyMemory（免费）」或「大模型（OpenAI 兼容）」。",
            "· 大模型可填 Base URL、模型名、API Key，支持 DeepSeek / OpenAI / 硅基流动 / 通义等兼容接口。",
            "· API Key 只以明文保存在本地 preferences.lua（已被 .gitignore 忽略），不会进入仓库。",
            "",
            "插入位置与样式：",
            "· 位置可选「所选文字正下方」（默认，左对齐选区）或「页面左边距」。",
            "· 默认自动匹配：根据选区的行高、行距和文字宽度估算原文字号，译文略小于原文（约为 85%），并贴近选区下方；取消设置里的「自动匹配」后可手动指定字体、字号、颜色与间距。",
            "· 字体默认按输出语言自动选择（中文用系统中文字体），颜色默认跟随文字工具；Xournal++ 文本不支持粗体/斜体。",
            "",
            "说明：",
            "· 点击「译」会调用浮窗自带的复制按钮读取选中文字，因此小浮窗会关闭、选区会取消。",
            "· 译文按页面文字拆成多行文本框，可用 Ctrl+Z 一次撤销整段。",
            "· 配置文件：config.lua（手写，可选）优先级低于设置窗口生成的 preferences.lua。",
            "· 不支持加密 PDF；仅在本页有 PDF 背景时有效。",
        }, "\n"),
        settingsTitle = "PdfTranslate 设置",
        helpButton = "使用说明",
        helpHideButton = "收起说明",
        sectionService = "翻译服务",
        providerLabel = "翻译引擎",
        providerMyMemory = "MyMemory（免费，无需 Key）",
        providerLLM = "大模型（OpenAI 兼容）",
        baseUrlLabel = "Base URL",
        modelLabel = "模型",
        apiKeyLabel = "API Key",
        showKeyLabel = "显示",
        apiKeyHint = "API Key 仅以明文保存在本地 preferences.lua，不会提交到仓库。",
        targetLangLabel = "目标语言",
        testButton = "测试连接",
        testing = "正在测试…",
        testNoLlm = "请先选择「大模型（OpenAI 兼容）」再测试。",
        testOk = "连接成功，返回译文：",
        testFail = "连接失败：",
        sectionInsert = "插入行为",
        autoInsertLabel = "翻译后自动插入页面（关闭则先预览）",
        positionLabel = "插入位置",
        positionBelow = "选区正下方（默认，左对齐选区）",
        positionPageLeft = "页面左边距（固定贴页面左侧；使用下方左边距）",
        positionHint = "自动模式下会贴近选区底部；“选区正下方”跟随选区左边，“页面左边距”才使用左边距。",
        leftMarginLabel = "左边距（仅页面左边距模式）",
        gapLabel = "译文与选区底部间距（手动样式时生效）",
        rightMarginLabel = "页面右边距",
        sectionStyle = "译文样式",
        followStyleLabel = "自动匹配选区字号与位置（推荐）",
        fontLabel = "字体",
        fontSizeLabel = "字号",
        colorLabel = "颜色",
        colorHint = "#RRGGBB；留空则跟随文字工具颜色",
        styleNote = "自动模式按选区行高、行距与文字宽度估算原文字号，译文约为其 85% 并贴近选区底部；取消勾选后可手动指定字体、字号、颜色与间距。Xournal++ 文本不支持粗体/斜体。",
        errKey = "使用大模型时，API Key 不能为空。",
        errBase = "使用大模型时，Base URL 不能为空，且应以 http:// 或 https:// 开头。",
        errModel = "使用大模型时，模型名不能为空。",
        errTarget = "目标语言不能为空。",
        errNumber = "左边距、间距、右边距必须是大于等于 0 的数字。",
        errFont = "自定义样式时，请选择字体，并将字号设在 6–72 之间。",
        errColor = "颜色格式应为 #RRGGBB（例如 #1A73E8），或留空跟随文字工具。",
        previewTitle = "翻译结果 — 选择是否插入",
        previewHint = "确认无误后点击「插入到页面」，或复制 / 关闭。",
        previewInsert = "插入到页面",
        previewCopy = "复制",
        previewCopied = "已复制",
        previewClose = "关闭",
        msgNoText = "没有读到选中的文字。\n请先用「选择线性 PDF 文本」工具拖选一段 PDF 文字，再点击小窗里的「译」。",
        msgNoRect = "无法确定选区在页面中的位置，已取消插入。\n（当前仅支持常规单栏/网格页面布局）",
        msgBusy = "正在翻译，请稍候…",
        msgErrPrefix = "翻译失败：",
        msgInsertPrefix = "插入译文失败：",
        msgTooLong = "选中的文字太长（超过 %d 个字符），请缩短选区后重试。",
    },
    en = {
        menuSettings = "PdfTranslate: Settings & Help...",
        buttonLabel = "译",
        buttonTooltip = "Translate selected text (PdfTranslate)",
        ok = "OK",
        cancel = "Cancel",
        save = "Save",
        saveFailed = "Could not save settings: ",
        helpTitle = "PdfTranslate Help",
        helpBody = table.concat({
            "PdfTranslate Help",
            "",
            "1. Use the Select Linear PDF Text tool (press W if ExcalidrawKeys is installed) to drag-select text on a PDF background until the small popup appears.",
            "2. Click the new \"译\" button in the popup.",
            "3. By default the translation is inserted below the selected text, then the plugin switches to the Select Object tool and selects the newly inserted translation so you can drag or adjust it right away. With \"auto insert\" off, a preview first lets you insert, copy or close.",
            "",
            "Translation service:",
            "- In the menu \"PdfTranslate: Settings & Help...\", choose MyMemory (free) or an OpenAI-compatible LLM.",
            "- The LLM option accepts a Base URL, model name and API key (DeepSeek / OpenAI / SiliconFlow / Qwen-compatible endpoints etc.).",
            "- The API key is stored in plain text only in the local preferences.lua (ignored by git) and never committed.",
            "",
            "Position and style:",
            "- Position is either \"below the selected text\" (default, left-aligned with the selection) or the page-left margin.",
            "- Auto-fit by default: estimates the source font size from the selection's line height, line spacing and text width, uses a slightly smaller translation (~85%) and tucks it close below the selection. Turn off \"Auto-fit\" in settings to set font, size, colour and gap manually.",
            "- Font defaults to an installed font suited to the target language and colour follows the Text tool. Xournal++ text has no bold/italic.",
            "",
            "Notes:",
            "- Clicking \"译\" triggers the popup's own Copy button to read the selected text, so the popup closes and the selection is cleared.",
            "- The translation is split into one text annotation per line; Ctrl+Z undoes the whole block in one step.",
            "- config.lua (optional, hand-written) has lower priority than preferences.lua written by the settings dialog.",
            "- Encrypted PDFs are not supported; the page needs a PDF background.",
        }, "\n"),
        settingsTitle = "PdfTranslate Settings",
        helpButton = "Help",
        helpHideButton = "Hide help",
        sectionService = "Translation service",
        providerLabel = "Engine",
        providerMyMemory = "MyMemory (free, no key)",
        providerLLM = "LLM (OpenAI-compatible)",
        baseUrlLabel = "Base URL",
        modelLabel = "Model",
        apiKeyLabel = "API key",
        showKeyLabel = "Show",
        apiKeyHint = "The API key is stored in plain text in the local preferences.lua and is never committed.",
        targetLangLabel = "Target language",
        testButton = "Test connection",
        testing = "Testing...",
        testNoLlm = "Select \"LLM (OpenAI-compatible)\" first to test.",
        testOk = "Connection OK, returned: ",
        testFail = "Connection failed: ",
        sectionInsert = "Insertion",
        autoInsertLabel = "Insert into the page automatically (off = preview first)",
        positionLabel = "Position",
        positionBelow = "Below selection (default, left-aligned)",
        positionPageLeft = "Page left margin (fixed at page left; uses left margin below)",
        positionHint = "In auto-fit mode the translation sits close below the selection; \"Below selection\" follows the selection's left edge, while \"Page left margin\" uses the left margin.",
        leftMarginLabel = "Left margin (page-left mode only)",
        gapLabel = "Gap below selection (manual style only)",
        rightMarginLabel = "Right margin",
        sectionStyle = "Translation style",
        followStyleLabel = "Auto-fit size & position to selection (recommended)",
        fontLabel = "Font",
        fontSizeLabel = "Size",
        colorLabel = "Colour",
        colorHint = "#RRGGBB; empty = follow the Text tool colour",
        styleNote = "Auto-fit estimates the source font from the selection's line height, line spacing and text width, uses ~85% of it and tucks the translation close below the selection. Untick it to set font, size, colour and gap manually. Xournal++ text has no bold or italic.",
        errKey = "An API key is required when using an LLM.",
        errBase = "Base URL is required and must start with http:// or https://.",
        errModel = "Model name is required when using an LLM.",
        errTarget = "Target language cannot be empty.",
        errNumber = "Left margin, gap and right margin must be numbers >= 0.",
        errFont = "For a custom style, pick a font and set size between 6 and 72.",
        errColor = "Colour must be #RRGGBB (e.g. #1A73E8), or empty to follow the Text tool.",
        previewTitle = "Translation - choose whether to insert",
        previewHint = "Click \"Insert into page\", or copy / close.",
        previewInsert = "Insert into page",
        previewCopy = "Copy",
        previewCopied = "Copied",
        previewClose = "Close",
        msgNoText = "No selected text was read.\nDrag-select some PDF text with Select Linear PDF Text first, then click \"译\" in the popup.",
        msgNoRect = "Could not locate the selection on the page; insertion cancelled.\n(Only regular single-column / grid page layouts are supported.)",
        msgBusy = "Translating, please wait...",
        msgErrPrefix = "Translation failed: ",
        msgInsertPrefix = "Inserting the translation failed: ",
        msgTooLong = "The selected text is too long (over %d characters). Select a shorter passage and try again.",
    },
}

local function TEXT()
    return STRINGS[M._language] or STRINGS.en
end

function pdfTranslateNoop()
end

-- ===== Small utilities =====

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function utf8CharLenAt(s, i)
    local b = s:byte(i)
    if not b then
        return 0
    end
    if b < 0x80 then
        return 1
    elseif b < 0xE0 then
        return 2
    elseif b < 0xF0 then
        return 3
    else
        return 4
    end
end

local function utf8Encode(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    else
        return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
            0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
end

local function utf8SafeCut(s, maxBytes)
    local i = 1
    local n = #s
    local cut = 0
    while i <= n do
        local l = utf8CharLenAt(s, i)
        if cut + l > maxBytes then
            break
        end
        cut = cut + l
        i = i + l
    end
    if cut == 0 and n > 0 then
        cut = utf8CharLenAt(s, 1)
    end
    return cut
end

local function urlEncode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

local function htmlUnescape(s)
    s = s:gsub("&quot;", '"'):gsub("&#39;", "'"):gsub("&apos;", "'")
    s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&")
    return s
end

-- ===== Minimal JSON decoder (enough for translation API responses) =====

local function jsonDecode(str)
    local pos = 1
    local function fail(msg)
        error("JSON: " .. tostring(msg) .. " at " .. tostring(pos), 0)
    end
    local function skipWs()
        while true do
            local c = str:sub(pos, pos)
            if c == " " or c == "\t" or c == "\n" or c == "\r" then
                pos = pos + 1
            else
                break
            end
        end
    end
    local parseValue
    local function parseString()
        pos = pos + 1 -- skip opening quote
        local out = {}
        while true do
            local c = str:sub(pos, pos)
            if c == "" then
                fail("unterminated string")
            elseif c == '"' then
                pos = pos + 1
                break
            elseif c == "\\" then
                pos = pos + 1
                local e = str:sub(pos, pos)
                if e == '"' or e == "\\" or e == "/" then
                    out[#out + 1] = e
                    pos = pos + 1
                elseif e == "b" then
                    out[#out + 1] = "\b"
                    pos = pos + 1
                elseif e == "f" then
                    out[#out + 1] = "\f"
                    pos = pos + 1
                elseif e == "n" then
                    out[#out + 1] = "\n"
                    pos = pos + 1
                elseif e == "r" then
                    out[#out + 1] = "\r"
                    pos = pos + 1
                elseif e == "t" then
                    out[#out + 1] = "\t"
                    pos = pos + 1
                elseif e == "u" then
                    local hex = str:sub(pos + 1, pos + 4)
                    local cp = tonumber(hex, 16)
                    if not cp then
                        fail("bad \\u escape")
                    end
                    pos = pos + 5
                    if cp >= 0xD800 and cp <= 0xDBFF then
                        if str:sub(pos, pos + 1) == "\\u" then
                            local cp2 = tonumber(str:sub(pos + 2, pos + 5), 16)
                            if cp2 and cp2 >= 0xDC00 and cp2 <= 0xDFFF then
                                cp = 0x10000 + (cp - 0xD800) * 0x400 + (cp2 - 0xDC00)
                                pos = pos + 6
                            end
                        end
                    end
                    out[#out + 1] = utf8Encode(cp)
                else
                    fail("bad escape")
                end
            else
                local j = pos
                while j <= #str do
                    local ch = str:sub(j, j)
                    if ch == '"' or ch == "\\" then
                        break
                    end
                    j = j + 1
                end
                out[#out + 1] = str:sub(pos, j - 1)
                pos = j
            end
        end
        return table.concat(out)
    end
    local function parseNumber()
        local num = str:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
        if not num or num == "" then
            fail("bad number")
        end
        pos = pos + #num
        return tonumber(num)
    end
    local function parseArray()
        pos = pos + 1
        local arr = {}
        local count = 0
        skipWs()
        if str:sub(pos, pos) == "]" then
            pos = pos + 1
            return arr
        end
        while true do
            count = count + 1
            arr[count] = parseValue()
            skipWs()
            local c = str:sub(pos, pos)
            if c == "," then
                pos = pos + 1
                skipWs()
            elseif c == "]" then
                pos = pos + 1
                break
            else
                fail("expected , or ]")
            end
        end
        return arr
    end
    local function parseObject()
        pos = pos + 1
        local obj = {}
        skipWs()
        if str:sub(pos, pos) == "}" then
            pos = pos + 1
            return obj
        end
        while true do
            skipWs()
            if str:sub(pos, pos) ~= '"' then
                fail("expected key")
            end
            local key = parseString()
            skipWs()
            if str:sub(pos, pos) ~= ":" then
                fail("expected :")
            end
            pos = pos + 1
            obj[key] = parseValue()
            skipWs()
            local c = str:sub(pos, pos)
            if c == "," then
                pos = pos + 1
            elseif c == "}" then
                pos = pos + 1
                break
            else
                fail("expected , or }")
            end
        end
        return obj
    end
    function parseValue()
        skipWs()
        local c = str:sub(pos, pos)
        if c == '"' then
            return parseString()
        elseif c == "{" then
            return parseObject()
        elseif c == "[" then
            return parseArray()
        elseif c == "t" and str:sub(pos, pos + 3) == "true" then
            pos = pos + 4
            return true
        elseif c == "f" and str:sub(pos, pos + 4) == "false" then
            pos = pos + 5
            return false
        elseif c == "n" and str:sub(pos, pos + 3) == "null" then
            pos = pos + 4
            return nil
        else
            return parseNumber()
        end
    end
    local value = parseValue()
    skipWs()
    return value
end

local function targetOfLangPair(langpair)
    return tostring(langpair):match("|([^|]+)$") or "zh-CN"
end

local cleanTranslation -- defined with the text helpers below

-- ===== JSON encoder (for LLM request bodies) =====

local function jsonEncode(value)
    local kind = type(value)
    if value == nil then
        return "null"
    elseif kind == "boolean" then
        return value and "true" or "false"
    elseif kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            return "null"
        end
        return tostring(value)
    elseif kind == "string" then
        local out = { '"' }
        for i = 1, #value do
            local b = value:byte(i)
            if b == 34 then
                out[#out + 1] = '\\"'
            elseif b == 92 then
                out[#out + 1] = '\\\\'
            elseif b == 8 then
                out[#out + 1] = '\\b'
            elseif b == 12 then
                out[#out + 1] = '\\f'
            elseif b == 10 then
                out[#out + 1] = '\\n'
            elseif b == 13 then
                out[#out + 1] = '\\r'
            elseif b == 9 then
                out[#out + 1] = '\\t'
            elseif b < 32 then
                out[#out + 1] = string.format('\\u%04x', b)
            else
                out[#out + 1] = string.char(b)
            end
        end
        out[#out + 1] = '"'
        return table.concat(out)
    elseif kind == "table" then
        local isArray = true
        local count = 0
        for k in pairs(value) do
            count = count + 1
            if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
                isArray = false
                break
            end
        end
        if isArray and count > 0 then
            local items = {}
            for i = 1, count do
                items[i] = jsonEncode(value[i])
            end
            return "[" .. table.concat(items, ",") .. "]"
        elseif count == 0 then
            return "{}"
        end
        local keys = {}
        for k in pairs(value) do
            if type(k) == "string" then
                keys[#keys + 1] = k
            end
        end
        table.sort(keys)
        local items = {}
        for _, k in ipairs(keys) do
            items[#items + 1] = jsonEncode(k) .. ":" .. jsonEncode(value[k])
        end
        return "{" .. table.concat(items, ",") .. "}"
    end
    return "null"
end

-- ===== OpenAI-compatible LLM helpers =====

local function normalizeLLMEndpoint(base)
    base = trim(base or "")
    base = base:gsub("/+$", "")
    if base:match("/chat/completions$") then
        return base
    end
    return base .. "/chat/completions"
end

local function languageDisplayName(code)
    local c = tostring(code or ""):lower()
    if c == "zh" or c == "zh-cn" or c == "zh-hans" or c == "zh-sg" then
        return "Simplified Chinese"
    elseif c == "zh-tw" or c == "zh-hk" or c == "zh-hant" then
        return "Traditional Chinese"
    elseif c == "en" or c == "en-us" or c == "en-gb" then
        return "English"
    elseif c == "ja" or c == "ja-jp" then
        return "Japanese"
    elseif c == "ko" or c == "ko-kr" then
        return "Korean"
    elseif c == "fr" then
        return "French"
    elseif c == "de" then
        return "German"
    elseif c == "es" then
        return "Spanish"
    elseif c == "ru" then
        return "Russian"
    end
    return code
end

local function buildLLMPayload(text, langpair, cfg)
    local target = targetOfLangPair(langpair)
    local systemPrompt = "You are a translation engine. Translate the user's text into "
        .. languageDisplayName(target)
        .. ". Output only the translation, with no explanation, no quotes and no code fences. "
        .. "Preserve formulas, symbols, numbers, citations and line breaks. "
        .. "Keep terms that must not be translated unchanged."
    local payload = {
        model = cfg.llmModel,
        messages = {
            { role = "system", content = systemPrompt },
            { role = "user", content = text },
        },
        temperature = 0.2,
        stream = false,
    }
    -- DeepSeek models (deepseek-flash / deepseek-v4-pro) enable thinking mode
    -- by default, and reasoning tokens are billed as output. Translation does
    -- not need it, so disable thinking for DeepSeek endpoints (keeps cost low
    -- and latency short; temperature also works only in non-thinking mode).
    local base = tostring(cfg.llmBaseUrl or ""):lower()
    if base:find("deepseek", 1, true) then
        payload.thinking = { type = "disabled" }
    end
    return payload
end

local function cleanLLMOutput(text)
    text = tostring(text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    text = trim(text)
    local fenced = text:match("^```[%w_%+%-]*\n(.-)\n```$")
    if fenced then
        text = trim(fenced)
    end
    return cleanTranslation(text)
end

local function parseLLMResponse(body, httpStatus)
    local ok, data = pcall(jsonDecode, body)
    if not ok or type(data) ~= "table" then
        local snippet = trim(tostring(body or "")):sub(1, 200)
        if httpStatus and (httpStatus < 200 or httpStatus >= 300) then
            return nil, "HTTP " .. tostring(httpStatus) .. (snippet ~= "" and (": " .. snippet) or "")
        end
        return nil, "invalid JSON response" .. (snippet ~= "" and (": " .. snippet) or "")
    end
    if type(data.error) == "table" then
        local msg = data.error.message or data.error.msg or data.error.detail
        if type(msg) == "string" and msg ~= "" then
            return nil, msg
        end
        return nil, "API error (HTTP " .. tostring(httpStatus or "?") .. ")"
    elseif type(data.error) == "string" and data.error ~= "" then
        return nil, data.error
    end
    local content = nil
    if type(data.choices) == "table" and type(data.choices[1]) == "table" then
        local message = data.choices[1].message
        if type(message) == "table" and type(message.content) == "string" then
            content = message.content
        end
    end
    if not content or content == "" then
        local detail = type(data.message) == "string" and data.message
            or (type(data.msg) == "string" and data.msg or nil)
        local statusPart = ""
        if httpStatus and (httpStatus < 200 or httpStatus >= 300) then
            statusPart = "HTTP " .. tostring(httpStatus) .. ": "
        end
        return nil, statusPart .. "unexpected response" .. (detail and (": " .. detail) or "")
    end
    local out = cleanLLMOutput(content)
    if out == "" then
        return nil, "empty translation"
    end
    return out
end

-- ===== Text preparation =====

local function cleanSourceText(text)
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    -- join hyphenated words split across lines: "equiva-\nlent" -> "equivalent"
    text = text:gsub("(%a)%-%s*\n%s*(%a)", "%1%2")
    text = text:gsub("%s+", " ")
    return trim(text)
end

cleanTranslation = function(text)
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("[ \t]+", " ")
    text = text:gsub(" *\n+ *", "\n")
    return trim(text)
end

local function containsCJK(text)
    local total, cjk = 0, 0
    for _, cp in utf8.codes(text) do
        total = total + 1
        if (cp >= 0x4E00 and cp <= 0x9FFF) or (cp >= 0x3400 and cp <= 0x4DBF)
            or (cp >= 0x3000 and cp <= 0x303F) or (cp >= 0xFF00 and cp <= 0xFFEF) then
            cjk = cjk + 1
        end
    end
    return cjk >= 1 and cjk * 4 >= total
end

local function chooseLangPair(text, cfg)
    if type(cfg.langpair) == "string" and cfg.langpair ~= "" and cfg.langpair ~= "auto" then
        return cfg.langpair
    end
    local target = cfg.targetLang or "zh-CN"
    if containsCJK(text) then
        if target:match("^zh") then
            return "zh-CN|en"
        end
        return "zh-CN|" .. target
    end
    return "en|" .. target
end

local function joinSeparator(langpair)
    local target = targetOfLangPair(langpair):lower()
    if target:sub(1, 2) == "zh" or target:sub(1, 2) == "ja" or target:sub(1, 2) == "ko" then
        return ""
    end
    return " "
end

local function splitSentences(text)
    local parts = {}
    local start = 1
    local n = #text
    for i = 1, n do
        local c = text:sub(i, i)
        if c == "." or c == "!" or c == "?" or c == ";" then
            local nxt = text:sub(i + 1, i + 1)
            if nxt == "" or nxt == " " or nxt == "\n" then
                parts[#parts + 1] = text:sub(start, i)
                start = i + 1
            end
        end
    end
    if start <= n then
        parts[#parts + 1] = text:sub(start)
    end
    return parts
end

local function splitToChunks(text, maxBytes)
    maxBytes = maxBytes or 450
    if #text <= maxBytes then
        return { text }
    end
    local chunks = {}
    local cur = ""
    local function flush()
        if cur ~= "" then
            chunks[#chunks + 1] = cur
            cur = ""
        end
    end
    for _, raw in ipairs(splitSentences(text)) do
        local part = trim(raw)
        if part ~= "" then
            if #part > maxBytes then
                flush()
                local piece = ""
                for word in part:gmatch("%S+") do
                    local cand = piece == "" and word or (piece .. " " .. word)
                    if #cand > maxBytes and piece ~= "" then
                        chunks[#chunks + 1] = piece
                        piece = word
                    else
                        piece = cand
                    end
                    while #piece > maxBytes do
                        local cut = utf8SafeCut(piece, maxBytes)
                        chunks[#chunks + 1] = piece:sub(1, cut)
                        piece = piece:sub(cut + 1)
                    end
                end
                if piece ~= "" then
                    chunks[#chunks + 1] = piece
                end
            else
                local cand = cur == "" and part or (cur .. " " .. part)
                if #cand > maxBytes and cur ~= "" then
                    chunks[#chunks + 1] = cur
                    cur = part
                else
                    cur = cand
                end
            end
        end
    end
    flush()
    return chunks
end

-- ===== Line wrapping for page text =====

local function charWidth(cp, size)
    if cp == 32 then
        return size * 0.30
    end
    if (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xF900 and cp <= 0xFAFF)
        or (cp >= 0xFF00 and cp <= 0xFFEF) or (cp >= 0x3000 and cp <= 0x303F) then
        return size
    end
    if cp >= 65 and cp <= 90 then
        return size * 0.68
    elseif cp >= 97 and cp <= 122 then
        return size * 0.52
    elseif cp >= 48 and cp <= 57 then
        return size * 0.56
    end
    return size * 0.55
end

local function isClosingPunct(cp)
    if cp == 0x3001 or cp == 0x3002 or cp == 0xFF0C or cp == 0xFF01 or cp == 0xFF1F
        or cp == 0xFF1B or cp == 0xFF1A or cp == 0x300D or cp == 0x300F or cp == 0x300B
        or cp == 0x3009 or cp == 0x3001 or cp == 0x201D or cp == 0x2019 or cp == 0xFF09 then
        return true
    end
    local c = (cp >= 32 and cp <= 126) and string.char(cp) or ""
    return c == "," or c == "." or c == "!" or c == "?" or c == ";" or c == ":" or c == ")"
        or c == "]" or c == "}" or c == "%"
end

local function wrapText(text, size, maxWidth)
    local lines = {}
    if maxWidth < size * 2 then
        maxWidth = size * 2
    end
    for paragraph in text:gmatch("[^\n]+") do
        local cur = {}
        local curW = 0
        for _, cp in utf8.codes(paragraph) do
            local w = charWidth(cp, size)
            if #cur > 0 and curW + w > maxWidth and not isClosingPunct(cp) then
                lines[#lines + 1] = table.concat(cur)
                cur = {}
                curW = 0
                if cp == 32 then
                    cp = nil -- drop the leading space of a wrapped line
                end
                if cp then
                    cur[1] = utf8Encode(cp)
                    curW = w
                end
            else
                cur[#cur + 1] = utf8Encode(cp)
                curW = curW + w
            end
        end
        if #cur > 0 then
            lines[#lines + 1] = table.concat(cur)
        elseif #paragraph == 0 then
            lines[#lines + 1] = ""
        end
    end
    if #lines == 0 then
        lines[1] = ""
    end
    return lines
end

-- ===== Settings and page layout geometry =====
--
-- Xournal++'s PDF text selection lives in a custom widget (GtkXournal) whose
-- pages are not Gtk child widgets, so canvas -> page coordinates are computed
-- by reproducing Layout::layoutPages() from Xournal++ 1.3.8:
--   display size = page points * displayZoom
--   displayZoom   = app.getZoom() * dpi / 72  (calibrated with the canvas size)
-- Layout defaults (single page / single column / grid) come from settings.xml.

local LAYOUT_PADDING = 10
local LAYOUT_PADDING_BETWEEN = 15
local LAYOUT_ROOM_FOR_SHADOW = 3

local function readSettings()
    local values = {}
    for _, path in ipairs(settingsPathCandidates()) do
        local content = readFile(path)
        if content then
            for name, value in content:gmatch('<property%s+name="([^"]+)"%s+value="([^"]*)"') do
                values[name] = value
            end
            break
        end
    end
    return values
end

local function parseLayoutSettings(st)
    local function bool(name, default)
        local v = st[name]
        if v == nil then
            return default
        end
        return v == "true" or v == "1"
    end
    local function num(name, default)
        return tonumber(st[name]) or default
    end
    return {
        numColumns = math.max(1, num("numColumns", 1)),
        numRows = math.max(1, num("numRows", 1)),
        viewFixedRows = bool("viewFixedRows", false),
        showPairedPages = bool("showPairedPages", false),
        layoutVertical = bool("layoutVertical", false),
        rightToLeft = bool("layoutRightToLeft", false),
        bottomToTop = bool("layoutBottomToTop", false),
        pairsOffset = num("numPairsOffset", 1),
        addHSpace = bool("addHorizontalSpace", false),
        hLeft = num("addHorizontalSpaceAmountLeft", 150),
        hRight = num("addHorizontalSpaceAmountRight", 150),
        addVSpace = bool("addVerticalSpace", false),
        vAbove = num("addVerticalSpaceAmountAbove", 150),
        vBelow = num("addVerticalSpaceAmountBelow", 150),
        unlimited = bool("unlimitedScrolling", false),
        presentation = bool("presentationMode", false),
    }
end

local function getDocStructure()
    local ok, ds = pcall(function()
        return app.getDocumentStructure()
    end)
    if ok and type(ds) == "table" and type(ds.pages) == "table" and #ds.pages > 0 then
        return ds
    end
    return nil
end

local function computePageRects()
    local ds = getDocStructure()
    if not ds then
        return nil
    end
    local canvas = M._canvas
    if not canvas then
        return nil
    end
    local okAlloc, canvasAlloc = pcall(function()
        return canvas:get_allocation()
    end)
    if not okAlloc or not canvasAlloc then
        return nil
    end
    local canvasW = tonumber(canvasAlloc.width) or 0
    local canvasH = tonumber(canvasAlloc.height) or 0
    local viewportW, viewportH = canvasW, canvasH
    pcall(function()
        local vp = canvas:get_parent()
        local hadj = vp:get_hadjustment()
        local vadj = vp:get_vadjustment()
        if hadj then
            viewportW = tonumber(hadj:get_page_size()) or viewportW
        end
        if vadj then
            viewportH = tonumber(vadj:get_page_size()) or viewportH
        end
    end)

    local lay = parseLayoutSettings(readSettings())
    local pages = ds.pages
    local n = #pages
    local cols, rows, vertical
    if lay.presentation then
        cols, rows, vertical = 1, 1, true
    else
        local nCols = lay.numColumns
        local nRows = lay.numRows
        vertical = lay.layoutVertical
        if lay.viewFixedRows then
            rows = math.max(1, nRows)
            cols = math.max(1, math.ceil(n / rows))
        else
            cols = math.max(1, nCols)
            rows = math.max(1, math.ceil(n / cols))
        end
    end

    -- page index (0-based) -> grid position
    local function gridOf(i)
        local c, r
        if vertical then
            c = math.floor(i / rows)
            r = i % rows
        else
            c = i % cols
            r = math.floor(i / cols)
        end
        if lay.rightToLeft then
            c = cols - 1 - c
        end
        if lay.bottomToTop then
            r = rows - 1 - r
        end
        return c, r
    end

    local pageBaseW, pageBaseH = {}, {}
    for i = 1, n do
        pageBaseW[i] = tonumber(pages[i].pageWidth) or 595.28
        pageBaseH[i] = tonumber(pages[i].pageHeight) or 841.89
    end

    -- Display zoom: Xournal++ multiplies the zoom by the screen DPI scale.
    local okZ, zoom = pcall(function()
        return app.getZoom()
    end)
    zoom = okZ and tonumber(zoom) or 1
    local okDpi, dpi = pcall(function()
        return app.getDisplayDpi()
    end)
    dpi = okDpi and tonumber(dpi) or 96
    local z = zoom * dpi / 72

    local padL = LAYOUT_PADDING + ((lay.addHSpace and not lay.unlimited) and lay.hLeft or 0)
    local padR = LAYOUT_PADDING + ((lay.addHSpace and not lay.unlimited) and lay.hRight or 0)
    local padT = LAYOUT_PADDING + ((lay.addVSpace and not lay.unlimited) and lay.vAbove or 0)
    local padB = LAYOUT_PADDING + ((lay.addVSpace and not lay.unlimited) and lay.vBelow or 0)

    -- Base column widths / row heights (sum of max page sizes per grid cell).
    local colBase, rowBase = {}, {}
    for c = 1, cols do
        colBase[c] = 0
    end
    for r = 1, rows do
        rowBase[r] = 0
    end
    for i = 1, n do
        local c, r = gridOf(i - 1)
        c, r = c + 1, r + 1
        if pageBaseW[i] > (colBase[c] or 0) then
            colBase[c] = pageBaseW[i]
        end
        if pageBaseH[i] > (rowBase[r] or 0) then
            rowBase[r] = pageBaseH[i]
        end
    end
    local sumWBase, sumHBase = 0, 0
    for c = 1, cols do
        sumWBase = sumWBase + colBase[c]
    end
    for r = 1, rows do
        sumHBase = sumHBase + rowBase[r]
    end

    -- Calibrate the display zoom from the scrollable canvas size, which is
    -- max(viewport, layout content size) and therefore reveals the exact scale.
    if not lay.showPairedPages and not lay.unlimited then
        if canvasH > viewportH + 0.5 and sumHBase > 0 then
            local zc = (canvasH - padT - padB - (rows - 1) * LAYOUT_PADDING_BETWEEN) / sumHBase
            if zc > 0.01 and zc < 100 then
                z = zc
            end
        elseif canvasW > viewportW + 0.5 and sumWBase > 0 then
            local zc = (canvasW - padL - padR - (cols - 1) * LAYOUT_PADDING_BETWEEN) / sumWBase
            if zc > 0.01 and zc < 100 then
                z = zc
            end
        end
    end
    if z <= 0.01 or z > 100 then
        return nil
    end

    local colW, rowH = {}, {}
    for c = 1, cols do
        colW[c] = colBase[c] * z
    end
    for r = 1, rows do
        rowH[r] = rowBase[r] * z
    end
    local sumW, sumH = 0, 0
    for c = 1, cols do
        sumW = sumW + colW[c]
    end
    for r = 1, rows do
        sumH = sumH + rowH[r]
    end

    local minWidth = math.floor(padL + padR + sumW + (cols - 1) * LAYOUT_PADDING_BETWEEN)
    local minHeight = math.floor(padT + padB + sumH + (rows - 1) * LAYOUT_PADDING_BETWEEN)
    local widthArg = math.max(minWidth, math.floor(viewportW + 0.5))
    local heightArg = math.max(minHeight, math.floor(viewportH + 0.5))
    local borderX = math.max(padL, math.floor((widthArg - minWidth) / 2))
    local borderY = math.max(padT, math.floor((heightArg - minHeight) / 2))

    -- grid cell -> page index (0-based), nil when empty
    local cell = {}
    for i = 1, n do
        local c, r = gridOf(i - 1)
        cell[c * 1000 + r] = i
    end

    local rects = {}
    local x, y = borderX, borderY
    local paired = lay.showPairedPages
    for r = 0, rows - 1 do
        for c = 0, cols - 1 do
            local idx = cell[c * 1000 + r]
            if idx then
                local dw = pageBaseW[idx] * z
                local dh = pageBaseH[idx] * z
                local columnPadding = colW[c + 1] - dw
                local paddingLeft, paddingRight
                if paired then
                    if c % 2 == 0 then
                        paddingLeft = (LAYOUT_PADDING_BETWEEN - LAYOUT_ROOM_FOR_SHADOW) + columnPadding
                        paddingRight = LAYOUT_ROOM_FOR_SHADOW
                    else
                        paddingLeft = LAYOUT_ROOM_FOR_SHADOW
                        paddingRight = (LAYOUT_PADDING_BETWEEN - LAYOUT_ROOM_FOR_SHADOW) + columnPadding
                    end
                else
                    paddingLeft = LAYOUT_PADDING_BETWEEN / 2 + columnPadding / 2
                    paddingRight = LAYOUT_PADDING_BETWEEN - paddingLeft + columnPadding
                end
                local px = math.floor(x + paddingLeft)
                local py = math.floor(y)
                rects[idx] = { x = px, y = py, width = dw, height = dh }
                x = x + dw + paddingRight
            else
                x = x + colW[c + 1] + LAYOUT_PADDING_BETWEEN
            end
        end
        x = borderX
        y = y + rowH[r + 1] + LAYOUT_PADDING_BETWEEN
    end

    return {
        rects = rects,
        z = z,
        currentPage = tonumber(ds.currentPage) or 1,
        pageCount = n,
    }
end

local PDF_TOOL_FIELDS = { "Tool_selectPdfTextLinear", "Tool_selectPdfTextRect" }

local function currentToolIsPdfSelect()
    local C = app and app.C
    if not C then
        return false
    end
    local ok, value = pcall(function()
        return app.getActionState("select-tool")
    end)
    if not ok then
        return false
    end
    for _, field in ipairs(PDF_TOOL_FIELDS) do
        if C[field] ~= nil and value == C[field] then
            return true
        end
    end
    return false
end

-- Convert a point in GtkXournal widget coordinates to (page index 1-based, pageX, pageY).
local function canvasPointToPage(cx, cy, layout)
    layout = layout or computePageRects()
    if not layout then
        return nil
    end
    for i = 1, layout.pageCount do
        local r = layout.rects[i]
        if r and cx >= r.x and cx <= r.x + r.width and cy >= r.y and cy <= r.y + r.height then
            return i, (cx - r.x) / layout.z, (cy - r.y) / layout.z
        end
    end
    -- fall back to the current page if the point is slightly outside
    local i = layout.currentPage
    if i >= 1 and i <= layout.pageCount and layout.rects[i] then
        local r = layout.rects[i]
        return i, (cx - r.x) / layout.z, (cy - r.y) / layout.z
    end
    return nil
end

-- Compute the anchors (in page coordinates) for a translation inserted below
-- the current selection rectangle (canvas coordinates).
local function selectionAnchor()
    local sel = M._selectionRect
    if not sel then
        return nil
    end
    local layout = computePageRects()
    if not layout then
        return nil
    end
    local left = math.min(sel.x1, sel.x2)
    local right = math.max(sel.x1, sel.x2)
    local top = math.min(sel.y1, sel.y2)
    local bottom = math.max(sel.y1, sel.y2)
    local pageIndex, pxLeft, pyTop = canvasPointToPage(left, top, layout)
    if not pageIndex then
        return nil
    end
    local _, pxRight, pyBottom = canvasPointToPage(right, bottom, layout)
    if not pxRight then
        pxRight = pxLeft
    end
    if not pyBottom then
        pyBottom = pyTop
    end
    local page = getDocStructure()
    local pageWidth = (page and page.pages[pageIndex] and tonumber(page.pages[pageIndex].pageWidth)) or 595.28
    local pageHeight = (page and page.pages[pageIndex] and tonumber(page.pages[pageIndex].pageHeight)) or 841.89
    local selLeft = math.min(pxLeft, pxRight)
    local selTop = math.min(pyTop, pyBottom)
    local selBottom = math.max(pyTop, pyBottom)
    return {
        pageIndex = pageIndex,
        selLeft = selLeft,
        selTop = selTop,
        selRight = math.max(pxLeft, pxRight),
        selBottom = selBottom,
        -- Legacy fields kept for convenience: x/y = selection bottom-left.
        x = selLeft,
        y = selBottom,
        pageWidth = pageWidth,
        pageHeight = pageHeight,
    }
end

-- ===== Translation providers =====

local function readAndDelete(path)
    local data = readFile(path)
    os.remove(path)
    return data
end

-- Runs curl asynchronously and calls callback(ok, body, err) on the main loop.
local function curlGet(url, timeoutSec, callback)
    local tmpdir = os.getenv("TEMP") or os.getenv("TMP") or "."
    M._requestSeq = (M._requestSeq or 0) + 1
    local base = string.format("%s\\xpp_pdf_translate_%d_%d", tmpdir, M._requestSeq, os.time())
    local outPath = base .. ".out"
    local errPath = base .. ".err"
    os.remove(outPath)
    os.remove(errPath)
    local curl = (type(CONFIG.curlPath) == "string" and CONFIG.curlPath ~= "") and CONFIG.curlPath
        or "C:\\Windows\\System32\\curl.exe"
    local argv = {
        curl,
        "-sS",
        "--max-time",
        tostring(timeoutSec),
        "--stderr",
        errPath,
        "-o",
        outPath,
        url,
    }
    local okNew, proc = pcall(function()
        return Gio.Subprocess.new(argv, Gio.SubprocessFlags.NONE)
    end)
    if not okNew or not proc then
        callback(false, nil, "curl unavailable: " .. tostring(proc))
        return
    end
    local done = false
    local started = os.time()
    local limit = (tonumber(timeoutSec) or 10) + 5
    local okAsync, errAsync = pcall(function()
        proc:wait_async(nil, function(obj, res)
            if done then
                return
            end
            done = true
            pcall(function()
                obj:wait_finish(res)
            end)
            local status = -1
            pcall(function()
                status = obj:get_exit_status()
            end)
            local body = readAndDelete(outPath)
            local errText = readAndDelete(errPath) or ""
            if status == 0 and type(body) == "string" and body ~= "" then
                callback(true, body, nil)
            else
                local msg = trim(errText)
                if msg == "" then
                    msg = "curl exit status " .. tostring(status)
                end
                callback(false, nil, msg)
            end
        end)
    end)
    if not okAsync then
        os.remove(outPath)
        os.remove(errPath)
        callback(false, nil, "request failed: " .. tostring(errAsync))
        return
    end
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
        if done then
            return false
        end
        if os.time() - started > limit then
            done = true
            pcall(function()
                proc:force_exit()
            end)
            os.remove(outPath)
            os.remove(errPath)
            callback(false, nil, "request timed out")
            return false
        end
        return true
    end)
end

local function parseMyMemory(body)
    local ok, data = pcall(jsonDecode, body)
    if not ok or type(data) ~= "table" then
        return nil, "invalid JSON response"
    end
    local rd = data.responseData
    local translated = type(rd) == "table" and rd.translatedText or nil
    if type(translated) ~= "string" or translated == "" then
        return nil, "unexpected response (status " .. tostring(data.responseStatus) .. ")"
    end
    local upper = translated:upper()
    if upper:find("MYMEMORY WARNING", 1, true) or upper:find("QUOTA", 1, true)
        or upper:find("USED ALL AVAILABLE FREE TRANSLATIONS", 1, true) then
        return nil, "free translation quota exceeded or blocked: " .. translated
    end
    translated = htmlUnescape(translated)
    translated = cleanTranslation(translated)
    if translated == "" then
        return nil, "empty translation"
    end
    return translated
end

local function translateText(text, callback)
    local cfg = CONFIG
    local langpair = chooseLangPair(text, cfg)
    local chunks = splitToChunks(text, tonumber(cfg.maxChunkBytes) or 450)
    local results = {}
    local idx = 0
    local function nextChunk()
        idx = idx + 1
        if idx > #chunks then
            callback(true, table.concat(results, joinSeparator(langpair)), langpair)
            return
        end
        local url = string.format(
            "https://api.mymemory.translated.net/get?q=%s&langpair=%s",
            urlEncode(chunks[idx]),
            urlEncode(langpair)
        )
        curlGet(url, tonumber(cfg.timeoutSec) or 10, function(ok, body, err)
            if not ok then
                callback(false, nil, nil, err)
                return
            end
            local translated, perr = parseMyMemory(body)
            if not translated then
                callback(false, nil, nil, perr)
                return
            end
            results[#results + 1] = translated
            nextChunk()
        end)
    end
    nextChunk()
end

local function curlConfigQuote(value)
    local s = tostring(value or "")
    s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("[\r\n]", " ")
    return '"' .. s .. '"'
end

local function writeWholeFile(path, content)
    local f, err = io.open(path, "w")
    if not f then
        return false, tostring(err)
    end
    f:write(content)
    f:close()
    return true, nil
end

local function parseHttpStatus(headers)
    if type(headers) ~= "string" then
        return nil
    end
    local last = nil
    for line in headers:gmatch("[^\r\n]+") do
        local code = line:match("^HTTP/%d[%d%.]*%s+(%d%d%d)")
        if code then
            last = tonumber(code)
        end
    end
    return last
end

-- POST JSON with curl. The URL, Authorization header (API key) and body path
-- are written to a temporary curl config / body file so the API key never
-- appears on the process command line. All temporary files are removed as
-- soon as the request finishes, fails or times out.
local function curlPostJSON(url, headers, body, timeoutSec, callback)
    local tmpdir = os.getenv("TEMP") or os.getenv("TMP") or "."
    tmpdir = tmpdir:gsub("\\", "/"):gsub("/+$", "")
    M._requestSeq = (M._requestSeq or 0) + 1
    local base = string.format("%s/xpp_pdf_llm_%d_%d", tmpdir, M._requestSeq, os.time())
    local cfgPath = base .. ".cfg"
    local bodyPath = base .. ".body"
    local outPath = base .. ".out"
    local headerPath = base .. ".hdr"
    local errPath = base .. ".err"

    local configLines = {
        "url = " .. curlConfigQuote(url),
        'request = "POST"',
    }
    for _, h in ipairs(headers or {}) do
        configLines[#configLines + 1] = "header = " .. curlConfigQuote(h)
    end
    configLines[#configLines + 1] = 'data-binary = "@' .. bodyPath .. '"'

    local function cleanup()
        for _, path in ipairs({ cfgPath, bodyPath, outPath, headerPath, errPath }) do
            os.remove(path)
        end
    end

    local okBody, errBody = writeWholeFile(bodyPath, body or "")
    local okCfg, errCfg = writeWholeFile(cfgPath, table.concat(configLines, "\n") .. "\n")
    if not okBody or not okCfg then
        cleanup()
        callback(false, nil, nil, "cannot write temp files: " .. tostring(errBody or errCfg))
        return
    end

    local timeout = tonumber(timeoutSec) or 60
    local curl = (type(CONFIG.curlPath) == "string" and CONFIG.curlPath ~= "") and CONFIG.curlPath
        or "C://Windows//System32//curl.exe"
    local argv = {
        curl,
        "-sS",
        "--max-time", tostring(timeout),
        "--stderr", errPath,
        "-o", outPath,
        "-D", headerPath,
        "--config", cfgPath,
    }
    local okNew, proc = pcall(function()
        return Gio.Subprocess.new(argv, Gio.SubprocessFlags.NONE)
    end)
    if not okNew or not proc then
        cleanup()
        callback(false, nil, nil, "curl unavailable: " .. tostring(proc))
        return
    end

    local done = false
    local started = os.time()
    local limit = timeout + 8
    local function finish(ok, bodyText, status, errText)
        if done then
            return
        end
        done = true
        local out = readFile(outPath)
        local hdr = readFile(headerPath)
        local err = readFile(errPath) or ""
        cleanup()
        if ok then
            callback(true, out or bodyText or "", parseHttpStatus(hdr), nil)
        else
            callback(false, nil, nil, errText or trim(err) or "request failed")
        end
    end

    local okAsync, errAsync = pcall(function()
        proc:wait_async(nil, function(obj, res)
            if done then
                return
            end
            pcall(function()
                obj:wait_finish(res)
            end)
            local status = -1
            pcall(function()
                status = obj:get_exit_status()
            end)
            local err = readFile(errPath) or ""
            local out = readFile(outPath)
            if status == 0 and type(out) == "string" then
                finish(true, out, nil, nil)
            else
                local msg = trim(err)
                if msg == "" then
                    msg = "curl exit status " .. tostring(status)
                end
                finish(false, nil, nil, msg)
            end
        end)
    end)
    if not okAsync then
        finish(false, nil, nil, "request failed: " .. tostring(errAsync))
        return
    end

    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
        if done then
            return false
        end
        if os.time() - started > limit then
            pcall(function()
                proc:force_exit()
            end)
            finish(false, nil, nil, "request timed out")
            return false
        end
        return true
    end)
end

-- Translate one block of text with an OpenAI-compatible chat completion API.
-- cfgOverride is used by the settings dialog's "Test connection" button.
local function translateWithLLM(text, callback, cfgOverride)
    local cfg = cfgOverride or CONFIG
    local base = trim(tostring(cfg.llmBaseUrl or ""))
    local model = trim(tostring(cfg.llmModel or ""))
    local key = trim(tostring(cfg.llmApiKey or ""))
    if key == "" then
        callback(false, nil, nil, TEXT().errKey)
        return
    end
    if base == "" or not base:match("^https?://") then
        callback(false, nil, nil, TEXT().errBase)
        return
    end
    if model == "" then
        callback(false, nil, nil, TEXT().errModel)
        return
    end
    local maxChars = tonumber(cfg.llmMaxInputChars) or 12000
    if maxChars > 0 and #text > maxChars then
        callback(false, nil, nil, string.format(TEXT().msgTooLong, maxChars))
        return
    end
    local langpair = chooseLangPair(text, cfg)
    local payload = buildLLMPayload(text, langpair, cfg)
    local headers = {
        "Content-Type: application/json",
        "Authorization: Bearer " .. key,
    }
    curlPostJSON(normalizeLLMEndpoint(base), headers, jsonEncode(payload), tonumber(cfg.llmTimeoutSec) or 60,
        function(ok, body, status, err)
            if not ok then
                callback(false, nil, nil, err)
                return
            end
            local translated, perr = parseLLMResponse(body, status)
            if not translated then
                callback(false, nil, nil, perr)
                return
            end
            callback(true, translated, langpair)
        end)
end

-- Dispatch to the configured provider.
local function translateAny(text, callback)
    if (CONFIG.provider or "mymemory") == "llm" then
        translateWithLLM(text, callback)
    else
        translateText(text, callback)
    end
end

-- ===== Font / insertion helpers =====

local function getAvailableFamilies()
    local ok, fonts = pcall(function()
        return app.getFonts()
    end)
    if ok and type(fonts) == "table" and type(fonts.families) == "table" then
        return fonts.families
    end
    return {}
end

local function findFamily(families, wanted)
    local target = wanted:lower()
    for _, name in ipairs(families) do
        if tostring(name):lower() == target then
            return tostring(name)
        end
    end
    return nil
end

local function pickCJKFont()
    local families = getAvailableFamilies()
    local preferred = {
        "Microsoft YaHei",
        "Microsoft YaHei UI",
        "Microsoft YaHei UI Light",
        "SimHei",
        "SimSun",
        "NSimSun",
        "Noto Sans CJK SC",
        "Source Han Sans SC",
        "WenQuanYi Micro Hei",
        "PingFang SC",
    }
    for _, name in ipairs(preferred) do
        local found = findFamily(families, name)
        if found then
            return found
        end
    end
    for _, name in ipairs(families) do
        local lower = tostring(name):lower()
        if lower:find("yahei", 1, true) or lower:find("simhei", 1, true) or lower:find("simsun", 1, true)
            or lower:find("cjk", 1, true) or lower:find("han sans", 1, true) then
            return tostring(name)
        end
    end
    return nil
end

local function clampValue(value, low, high)
    if value < low then
        return low
    end
    if value > high then
        return high
    end
    return value
end

-- Estimate the source font size and a suitable vertical gap from the selection
-- rectangle and the copied lines. A drag rectangle is usually a little larger
-- than the text, so take the smaller of the height-based and width-based
-- estimates; this also keeps multi-line selections from overestimating.
local function selectionMetrics(anchor, sourceText, cfg)
    local src = tostring(sourceText or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local lineCount, maxUnits = 0, 0
    local function lineUnits(line)
        local units = 0
        local ok = pcall(function()
            for _, cp in utf8.codes(line) do
                units = units + charWidth(cp, 1)
            end
        end)
        if not ok then
            units = #line * 0.52
        end
        return units
    end
    for line in (src .. "\n"):gmatch("(.-)\n") do
        local cleaned = line:gsub("^%s+", ""):gsub("%s+$", "")
        if cleaned ~= "" then
            lineCount = lineCount + 1
            local units = lineUnits(cleaned)
            if units > maxUnits then
                maxUnits = units
            end
        end
    end
    if lineCount == 0 then
        local cleaned = trim(src)
        if cleaned ~= "" then
            lineCount = 1
            maxUnits = lineUnits(cleaned)
        end
    end

    local selLeft = tonumber(anchor.selLeft or anchor.x) or 0
    local selRight = tonumber(anchor.selRight) or selLeft
    local selTop = tonumber(anchor.selTop) or 0
    local selBottom = tonumber(anchor.selBottom or anchor.y) or 0
    local selW = math.max(0, selRight - selLeft)
    local selH = math.max(0, selBottom - selTop)

    local candidates = {}
    local pitch = nil
    if selH > 0 and lineCount > 0 then
        pitch = selH / lineCount
        if pitch >= 4 and pitch <= 120 then
            candidates[#candidates + 1] = pitch / 1.28
        end
    end
    if selW > 0 and maxUnits > 0 then
        local widthSize = selW / maxUnits
        if widthSize >= 4 and widthSize <= 96 then
            candidates[#candidates + 1] = widthSize
        end
    end
    local origSize = nil
    for _, v in ipairs(candidates) do
        if origSize == nil or v < origSize then
            origSize = v
        end
    end
    if not origSize then
        origSize = 12
    end
    origSize = clampValue(origSize, 5, 72)

    local config = cfg or CONFIG
    local scale = tonumber(config.autoFontScale) or 0.85
    scale = clampValue(scale, 0.3, 1.2)
    local fontSize = clampValue(origSize * scale, 6, 48)
    fontSize = math.floor(fontSize * 2 + 0.5) / 2

    if not pitch or pitch <= 0 then
        pitch = origSize * 1.25
    end
    -- Keep the translation close to the selection instead of pushing it down
    -- with the old fixed gap, which could collide with the next PDF line.
    local gap = clampValue(pitch * 0.08, 1.5, 4)
    return {
        origSize = origSize,
        fontSize = fontSize,
        gap = gap,
        linePitch = pitch,
        lineCount = lineCount,
    }
end

local function resolveFont(langpair, metrics)
    local cfg = CONFIG
    local current = nil
    pcall(function()
        local f = app.getFont()
        if type(f) == "table" then
            current = f
        end
    end)
    local configured = tonumber(cfg.fontSize)
    local autoSize = not configured or configured <= 0
    local size
    if autoSize then
        size = (metrics and metrics.fontSize) or (current and tonumber(current.size)) or 12
    else
        size = configured
    end
    local name = cfg.fontName
    if type(name) ~= "string" or name == "" then
        local target = targetOfLangPair(langpair):lower()
        local needsCJK = target:sub(1, 2) == "zh" or target:sub(1, 2) == "ja" or target:sub(1, 2) == "ko"
        if needsCJK then
            name = pickCJKFont() or (current and current.name) or "Microsoft YaHei"
        else
            name = (current and current.name) or "Arial"
        end
    end
    return name, size, autoSize
end

local function resolveColor()
    if CONFIG.color ~= nil then
        return CONFIG.color
    end
    local color = 0
    pcall(function()
        local info = app.getToolInfo("text")
        if type(info) == "table" and info.color ~= nil then
            color = info.color
        end
    end)
    return color
end

-- Resolve where the translation starts and how wide it may wrap.
--   positionMode == "below"    -> below the selection, left-aligned with it
--   positionMode == "pageLeft" -> page left margin, still below the selection
-- gapOverride is the auto-computed gap in automatic mode; nil uses cfg.gap.
local function resolvePlacement(anchor, cfg, fontSize, gapOverride)
    local pageWidth = tonumber(anchor.pageWidth) or 595.28
    local rightMargin = tonumber(cfg.rightMargin) or 28
    local x
    if (cfg.positionMode or "below") == "pageLeft" then
        x = tonumber(cfg.pageMarginLeft) or 28
    else
        x = tonumber(anchor.selLeft or anchor.x) or 0
    end
    if x < 0 then
        x = 0
    end
    local maxX = math.max(0, pageWidth - rightMargin - fontSize * 2)
    if x > maxX then
        x = maxX
    end
    local gap = tonumber(gapOverride)
    if gap == nil then
        gap = tonumber(cfg.gap) or 10
    end
    local y = (tonumber(anchor.selBottom or anchor.y) or 0) + gap
    local avail = pageWidth - x - rightMargin
    if avail < fontSize * 4 then
        avail = math.max(fontSize * 4, pageWidth - x - 8)
    end
    return x, y, avail
end

-- Switch to the Select Object tool and select the freshly inserted text
-- references returned by app.addTexts, so the translation can be moved or
-- resized immediately.
local function selectInsertedTexts(refs)
    if type(refs) ~= "table" or #refs == 0 then
        return false
    end
    local C = app and app.C
    local target = (C and C.Tool_selectObject) or 10
    pcall(function()
        app.uiAction({ action = "ACTION_TOOL_SELECT_OBJECT" })
    end)
    local current = nil
    pcall(function()
        current = app.getActionState("select-tool")
    end)
    if current ~= target then
        pcall(function()
            app.changeActionState("select-tool", target)
        end)
    end
    pcall(function()
        app.clearSelection()
    end)
    local ok = pcall(function()
        app.addToSelection(refs)
    end)
    pcall(function()
        app.refreshPage()
    end)
    return ok
end

local function insertTranslation(translated, langpair, anchor, sourceText, callback)
    local cfg = CONFIG
    local metrics = selectionMetrics(anchor, sourceText, cfg)
    local fontName, fontSize, autoSize = resolveFont(langpair, metrics)
    local color = resolveColor()
    -- Double/triple-click selections only record the click point (zero height).
    -- Move just past the clicked line's descent (not a whole line pitch, which
    -- pushed the translation onto the following line or two lines down).
    local placeAnchor = anchor
    local selH = (tonumber(anchor.selBottom) or 0) - (tonumber(anchor.selTop) or 0)
    if selH < 2 then
        placeAnchor = shallowCopy(anchor)
        local descent = math.max(1.5, metrics.origSize * 0.22)
        placeAnchor.selBottom = (tonumber(anchor.selBottom or anchor.y) or 0) + descent
    end
    local x, y0, avail = resolvePlacement(placeAnchor, cfg, fontSize, autoSize and metrics.gap or nil)
    local lines = wrapText(translated, fontSize, avail)
    local lineHeight = fontSize * (tonumber(cfg.lineHeightFactor) or 1.35)
    local texts = {}
    for i, line in ipairs(lines) do
        if line ~= "" then
            texts[#texts + 1] = {
                text = line,
                x = x,
                y = y0 + (i - 1) * lineHeight,
                font = { name = fontName, size = fontSize },
                color = color,
            }
        end
    end
    if #texts == 0 then
        callback(false, "no lines to insert")
        return
    end
    local ok, refs = pcall(function()
        return app.addTexts({
            texts = texts,
            allowUndoRedoAction = "grouped",
        })
    end)
    if ok then
        pcall(function()
            app.refreshPage()
        end)
        selectInsertedTexts(refs)
        callback(true, nil)
    else
        -- Fall back to one call per line (still grouped if supported).
        local inserted = 0
        local allRefs = {}
        for _, item in ipairs(texts) do
            local okLine, lineRefs = pcall(function()
                return app.addTexts({
                    texts = { item },
                    allowUndoRedoAction = "individual",
                })
            end)
            if okLine then
                inserted = inserted + 1
                if type(lineRefs) == "table" then
                    for _, ref in ipairs(lineRefs) do
                        allRefs[#allRefs + 1] = ref
                    end
                end
            end
        end
        if inserted > 0 then
            pcall(function()
                app.refreshPage()
            end)
            selectInsertedTexts(allRefs)
            callback(true, nil)
        else
            callback(false, tostring(refs))
        end
    end
end

-- ===== Dialogs =====

local function showError(message)
    local ok = pcall(function()
        app.openDialog(message, { TEXT().ok }, "pdfTranslateNoop", true)
    end)
    if not ok then
        M._lastError = message
    end
end

function pdfTranslateHelp()
    local status
    if M._injected then
        status = M._language == "zh" and "状态：翻译按钮已注入到 PDF 文本选择小窗。"
            or "Status: translation button injected into the PDF text selection popup."
    else
        status = M._language == "zh"
            and ("状态：尚未找到 PDF 文本选择小窗。" .. (M._lastError and ("\n" .. M._lastError) or ""))
            or ("Status: PDF text selection popup not found yet." .. (M._lastError and ("\n" .. M._lastError) or ""))
    end
    local cfgLine = (M._language == "zh" and "配置文件：" or "Config file: ")
        .. tostring(M._configPath or "-")
        .. (M._language == "zh" and "\n设置文件：" or "\nPreferences: ")
        .. tostring(M._preferencesPath or "-")
    local message = TEXT().helpBody .. "\n\n" .. status .. "\n" .. cfgLine
    pcall(function()
        app.openDialog(message, { TEXT().ok }, "pdfTranslateNoop", false)
    end)
end

local function responseIdOf(...)
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "number" then
            return v
        end
    end
    return nil
end

local function colorToHex(color)
    if type(color) == "number" then
        return string.format("#%06X", math.floor(color) % 0x1000000)
    end
    return ""
end

-- Returns valid(true, numberOrNil) or valid(false, nil). Empty input is valid
-- and means "follow the Text tool colour".
local function parseColorInput(text)
    local raw = trim(tostring(text or ""))
    if raw == "" then
        return true, nil
    end
    local hex = raw:match("^#?(%x%x%x%x%x%x)$")
    if not hex then
        local short = raw:match("^#?(%x%x%x)$")
        if short then
            hex = short:sub(1, 1):rep(2) .. short:sub(2, 2):rep(2) .. short:sub(3, 3):rep(2)
        end
    end
    if not hex then
        return false, nil
    end
    return true, tonumber(hex, 16)
end

-- ===== Preview dialog (autoInsert == false) =====

local function showPreviewDialog(translated, anchor, langpair, sourceText)
    if not Gtk then
        showError("GTK unavailable")
        return
    end
    if M._previewDialog then
        pcall(function()
            M._previewDialog:destroy()
        end)
        M._previewDialog = nil
    end

    local okDlg, dlg = pcall(function()
        return Gtk.Dialog.new()
    end)
    if not okDlg or not dlg then
        showError("cannot create preview dialog: " .. tostring(dlg))
        return
    end
    pcall(function()
        dlg:set_title(TEXT().previewTitle)
        if M._window then
            dlg:set_transient_for(M._window)
        end
        dlg:set_modal(true)
        dlg:set_default_size(560, 360)
    end)

    local content = dlg:get_content_area()
    pcall(function()
        content:set_spacing(8)
        content:set_margin_start(12)
        content:set_margin_end(12)
        content:set_margin_top(10)
        content:set_margin_bottom(6)
    end)
    local hint = Gtk.Label.new(TEXT().previewHint)
    pcall(function()
        hint:set_xalign(0)
        hint:set_line_wrap(true)
    end)
    content:pack_start(hint, false, false, 0)

    local scrolled = Gtk.ScrolledWindow.new()
    pcall(function()
        scrolled:set_hexpand(true)
        scrolled:set_vexpand(true)
        scrolled:set_shadow_type(1) -- Gtk.ShadowType.IN
    end)
    local view = Gtk.TextView.new()
    pcall(function()
        view:set_editable(false)
        view:set_cursor_visible(false)
        view:set_wrap_mode(2) -- Gtk.WrapMode.WORD_CHAR
        view:set_left_margin(10)
        view:set_right_margin(10)
        view:set_top_margin(8)
        view:set_bottom_margin(8)
    end)
    local buffer = view:get_buffer()
    -- LuaGObject requires the explicit length (-1 = NUL terminated).
    buffer:set_text(translated, -1)
    scrolled:add(view)
    content:pack_start(scrolled, true, true, 0)

    local btnInsert = dlg:add_button(TEXT().previewInsert, 101)
    local btnCopy = dlg:add_button(TEXT().previewCopy, 102)
    dlg:add_button(TEXT().previewClose, 103)
    pcall(function()
        if btnInsert then
            btnInsert:set_can_default(true)
            btnInsert:grab_default()
        end
    end)

    local function closeDialog()
        M._previewDialog = nil
        pcall(function()
            dlg:destroy()
        end)
    end

    dlg.on_response:connect(function(...)
        local id = responseIdOf(...)
        if id == 101 then
            closeDialog()
            insertTranslation(translated, langpair, anchor, sourceText, function(okIns, errIns)
                if not okIns then
                    showError(TEXT().msgInsertPrefix .. tostring(errIns))
                end
            end)
        elseif id == 102 then
            pcall(function()
                local clip = Gtk.Clipboard.get_default(Gdk.Display.get_default())
                clip:set_text(translated, -1)
                if btnCopy then
                    btnCopy:set_label(TEXT().previewCopied)
                end
            end)
        elseif id == 103 or id == -4 or id == -6 then
            closeDialog()
        end
    end, nil, false)
    dlg.on_delete_event:connect(function()
        closeDialog()
        return false
    end, nil, false)

    M._previewDialog = dlg
    dlg:show_all()
    pcall(function()
        dlg:present()
    end)
end

-- ===== Settings dialog =====

local function addSettingsSection(box, title)
    local heading = Gtk.Label.new(title)
    pcall(function()
        heading:set_xalign(0)
        heading:set_margin_top(10)
        heading:set_markup("<b>" .. title:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;") .. "</b>")
    end)
    box:pack_start(heading, false, false, 0)
    local grid = Gtk.Grid.new()
    pcall(function()
        grid:set_column_spacing(10)
        grid:set_row_spacing(6)
        grid:set_margin_start(12)
    end)
    box:pack_start(grid, false, false, 0)
    return grid
end

local function addGridRow(grid, row, labelText, widget)
    local label = Gtk.Label.new(labelText)
    pcall(function()
        label:set_xalign(0)
    end)
    grid:attach(label, 0, row, 1, 1)
    grid:attach(widget, 1, row, 1, 1)
    pcall(function()
        widget:set_hexpand(true)
    end)
    return label
end

function pdfTranslateSettings()
    if not (Gtk and Gio) then
        showError("GTK unavailable")
        return
    end
    if M._settingsDialog then
        pcall(function()
            M._settingsDialog:present()
        end)
        return
    end

    local okDlg, dlg = pcall(function()
        return Gtk.Dialog.new()
    end)
    if not okDlg or not dlg then
        showError("cannot create settings dialog: " .. tostring(dlg))
        return
    end
    pcall(function()
        dlg:set_title(TEXT().settingsTitle)
        if M._window then
            dlg:set_transient_for(M._window)
        end
        dlg:set_modal(true)
        dlg:set_default_size(640, 640)
    end)

    local content = dlg:get_content_area()
    pcall(function()
        content:set_spacing(8)
        content:set_margin_start(14)
        content:set_margin_end(14)
        content:set_margin_top(10)
        content:set_margin_bottom(8)
    end)
    local scrolled = Gtk.ScrolledWindow.new()
    pcall(function()
        scrolled:set_hexpand(true)
        scrolled:set_vexpand(true)
    end)
    content:pack_start(scrolled, true, true, 0)
    local box = Gtk.Box.new(1, 6) -- Gtk.Orientation.VERTICAL
    scrolled:add(box)

    -- Built-in usage help, toggled by the "Help" button in the action area,
    -- so the plugin only needs a single menu entry.
    local helpLabel = Gtk.Label.new(TEXT().helpBody)
    pcall(function()
        helpLabel:set_xalign(0)
        helpLabel:set_line_wrap(true)
        helpLabel:set_selectable(true)
        helpLabel:set_margin_start(6)
        helpLabel:set_margin_end(6)
        helpLabel:set_margin_top(6)
        helpLabel:set_margin_bottom(6)
    end)
    pcall(function()
        helpLabel:set_no_show_all(true)
    end)
    pcall(function()
        helpLabel:set_visible(false)
    end)
    box:pack_start(helpLabel, false, false, 0)

    -- ---- Service ----
    local grid1 = addSettingsSection(box, TEXT().sectionService)

    local providerCombo = Gtk.ComboBoxText.new()
    providerCombo:append("mymemory", TEXT().providerMyMemory)
    providerCombo:append("llm", TEXT().providerLLM)
    providerCombo:set_active_id(CONFIG.provider == "llm" and "llm" or "mymemory")
    addGridRow(grid1, 0, TEXT().providerLabel, providerCombo)

    local baseEntry = Gtk.Entry.new()
    baseEntry:set_text(tostring(CONFIG.llmBaseUrl or ""))
    addGridRow(grid1, 1, TEXT().baseUrlLabel, baseEntry)

    local modelEntry = Gtk.Entry.new()
    modelEntry:set_text(tostring(CONFIG.llmModel or ""))
    addGridRow(grid1, 2, TEXT().modelLabel, modelEntry)

    local keyBox = Gtk.Box.new(0, 6) -- horizontal
    local keyEntry = Gtk.Entry.new()
    keyEntry:set_text(tostring(CONFIG.llmApiKey or ""))
    pcall(function()
        keyEntry:set_visibility(false)
        keyEntry:set_hexpand(true)
    end)
    local showKeyCheck = Gtk.CheckButton.new_with_label(TEXT().showKeyLabel)
    showKeyCheck:set_active(false)
    showKeyCheck.on_toggled:connect(function(...)
        local active = showKeyCheck:get_active()
        pcall(function()
            keyEntry:set_visibility(active and true or false)
        end)
    end, nil, false)
    keyBox:pack_start(keyEntry, true, true, 0)
    keyBox:pack_start(showKeyCheck, false, false, 0)
    addGridRow(grid1, 3, TEXT().apiKeyLabel, keyBox)

    local keyHint = Gtk.Label.new(TEXT().apiKeyHint)
    pcall(function()
        keyHint:set_xalign(0)
        keyHint:set_line_wrap(true)
        keyHint:set_margin_start(12)
    end)
    grid1:attach(keyHint, 0, 4, 2, 1)

    local targetEntry = Gtk.Entry.new()
    targetEntry:set_text(tostring(CONFIG.targetLang or "zh-CN"))
    addGridRow(grid1, 5, TEXT().targetLangLabel, targetEntry)

    local llmWidgets = { baseEntry, modelEntry, keyBox, targetEntry }

    -- ---- Insertion ----
    local grid2 = addSettingsSection(box, TEXT().sectionInsert)
    local autoCheck = Gtk.CheckButton.new_with_label(TEXT().autoInsertLabel)
    autoCheck:set_active(CONFIG.autoInsert ~= false)
    grid2:attach(autoCheck, 0, 0, 2, 1)

    local posCombo = Gtk.ComboBoxText.new()
    posCombo:append("below", TEXT().positionBelow)
    posCombo:append("pageLeft", TEXT().positionPageLeft)
    posCombo:set_active_id(CONFIG.positionMode == "pageLeft" and "pageLeft" or "below")
    addGridRow(grid2, 1, TEXT().positionLabel, posCombo)

    local positionHint = Gtk.Label.new(TEXT().positionHint)
    pcall(function()
        positionHint:set_xalign(0)
        positionHint:set_line_wrap(true)
        positionHint:set_margin_start(12)
        positionHint:set_margin_bottom(4)
    end)
    grid2:attach(positionHint, 0, 2, 2, 1)

    local leftSpin = Gtk.SpinButton.new_with_range(0, 300, 1)
    leftSpin:set_value(tonumber(CONFIG.pageMarginLeft) or 28)
    addGridRow(grid2, 3, TEXT().leftMarginLabel, leftSpin)

    local gapSpin = Gtk.SpinButton.new_with_range(0, 200, 1)
    gapSpin:set_value(tonumber(CONFIG.gap) or 10)
    addGridRow(grid2, 4, TEXT().gapLabel, gapSpin)

    local rightSpin = Gtk.SpinButton.new_with_range(0, 300, 1)
    rightSpin:set_value(tonumber(CONFIG.rightMargin) or 28)
    addGridRow(grid2, 5, TEXT().rightMarginLabel, rightSpin)

    -- ---- Style ----
    local grid3 = addSettingsSection(box, TEXT().sectionStyle)
    local followAuto = (CONFIG.fontName == nil or CONFIG.fontName == "")
        and (tonumber(CONFIG.fontSize) or 0) <= 0 and CONFIG.color == nil
    local followCheck = Gtk.CheckButton.new_with_label(TEXT().followStyleLabel)
    followCheck:set_active(followAuto and true or false)
    grid3:attach(followCheck, 0, 0, 2, 1)

    local fontCombo = Gtk.ComboBoxText.new()
    local families = getAvailableFamilies()
    local seenFonts = {}
    for _, name in ipairs(families) do
        local text = tostring(name)
        if text ~= "" and not seenFonts[text] then
            seenFonts[text] = true
            fontCombo:append(text, text)
        end
    end
    local initialFont = tostring(CONFIG.fontName or "")
    if initialFont == "" then
        initialFont = pickCJKFont() or "Microsoft YaHei"
    end
    if not seenFonts[initialFont] then
        fontCombo:append(initialFont, initialFont)
        seenFonts[initialFont] = true
    end
    fontCombo:set_active_id(initialFont)
    addGridRow(grid3, 1, TEXT().fontLabel, fontCombo)

    local fontSpin = Gtk.SpinButton.new_with_range(6, 72, 1)
    fontSpin:set_value((tonumber(CONFIG.fontSize) or 0) > 0 and tonumber(CONFIG.fontSize) or 12)
    addGridRow(grid3, 2, TEXT().fontSizeLabel, fontSpin)

    local colorEntry = Gtk.Entry.new()
    colorEntry:set_text(colorToHex(CONFIG.color))
    colorEntry:set_placeholder_text(TEXT().colorHint)
    addGridRow(grid3, 3, TEXT().colorLabel, colorEntry)

    local styleNote = Gtk.Label.new(TEXT().styleNote)
    pcall(function()
        styleNote:set_xalign(0)
        styleNote:set_line_wrap(true)
        styleNote:set_margin_start(12)
    end)
    grid3:attach(styleNote, 0, 4, 2, 1)

    local styleWidgets = { fontCombo, fontSpin, colorEntry }

    local statusLabel = Gtk.Label.new("")
    pcall(function()
        statusLabel:set_xalign(0)
        statusLabel:set_line_wrap(true)
        statusLabel:set_margin_start(12)
        statusLabel:set_margin_top(6)
    end)
    box:pack_start(statusLabel, false, false, 0)

    local function updateSensitivity()
        local isLLM = providerCombo:get_active_id() == "llm"
        for _, w in ipairs(llmWidgets) do
            pcall(function()
                w:set_sensitive(isLLM)
            end)
        end
        pcall(function()
            showKeyCheck:set_sensitive(isLLM)
        end)
        local custom = not followCheck:get_active()
        for _, w in ipairs(styleWidgets) do
            pcall(function()
                w:set_sensitive(custom)
            end)
        end
        pcall(function()
            leftSpin:set_sensitive(posCombo:get_active_id() == "pageLeft")
        end)
        pcall(function()
            gapSpin:set_sensitive(not followCheck:get_active())
        end)
    end
    providerCombo.on_changed:connect(function()
        updateSensitivity()
    end, nil, false)
    posCombo.on_changed:connect(function()
        updateSensitivity()
    end, nil, false)
    followCheck.on_toggled:connect(function()
        updateSensitivity()
    end, nil, false)
    updateSensitivity()

    -- Read and validate the fields. Returns table or nil, error message.
    local function readForm()
        local provider = providerCombo:get_active_id() or "mymemory"
        local targetLang = trim(targetEntry:get_text())
        if targetLang == "" then
            return nil, TEXT().errTarget
        end
        local base = trim(baseEntry:get_text())
        local model = trim(modelEntry:get_text())
        local key = trim(keyEntry:get_text())
        if provider == "llm" then
            if key == "" then
                return nil, TEXT().errKey
            end
            if base == "" or not base:match("^https?://") then
                return nil, TEXT().errBase
            end
            if model == "" then
                return nil, TEXT().errModel
            end
        end
        local pageMargin = tonumber(leftSpin:get_value()) or -1
        local gap = tonumber(gapSpin:get_value()) or -1
        local rightMargin = tonumber(rightSpin:get_value()) or -1
        if pageMargin < 0 or gap < 0 or rightMargin < 0 then
            return nil, TEXT().errNumber
        end
        local fontName, fontSize, color = "", 0, nil
        if not followCheck:get_active() then
            fontName = fontCombo:get_active_id() or ""
            fontSize = tonumber(fontSpin:get_value()) or 0
            if fontName == "" or fontSize < 6 or fontSize > 72 then
                return nil, TEXT().errFont
            end
            local okColor, parsed = parseColorInput(colorEntry:get_text())
            if not okColor then
                return nil, TEXT().errColor
            end
            color = parsed
        end
        return {
            provider = provider,
            targetLang = targetLang,
            llmBaseUrl = base,
            llmModel = model,
            llmApiKey = key,
            autoInsert = autoCheck:get_active() and true or false,
            positionMode = posCombo:get_active_id() or "below",
            pageMarginLeft = pageMargin,
            gap = gap,
            rightMargin = rightMargin,
            fontName = fontName,
            fontSize = fontSize,
            color = color,
            langpair = CONFIG.langpair,
            llmTimeoutSec = CONFIG.llmTimeoutSec,
            llmMaxInputChars = CONFIG.llmMaxInputChars,
            lineHeightFactor = CONFIG.lineHeightFactor,
        }
    end

    dlg:add_button(TEXT().testButton, 4)
    dlg:add_button(TEXT().helpButton, 5)
    dlg:add_button(TEXT().cancel, 3)
    dlg:add_button(TEXT().save, 1)
    local testButton = nil
    local helpButton = nil
    pcall(function()
        testButton = dlg:get_widget_for_response(4)
    end)
    pcall(function()
        helpButton = dlg:get_widget_for_response(5)
    end)

    local function closeDialog()
        M._settingsDialog = nil
        pcall(function()
            dlg:destroy()
        end)
    end

    dlg.on_response:connect(function(...)
        local id = responseIdOf(...)
        if id == 1 then
            local form, err = readForm()
            if not form then
                showError(tostring(err))
                return
            end
            local okSave, saveErr = savePreferences(form)
            if not okSave then
                showError(TEXT().saveFailed .. tostring(saveErr))
                return
            end
            for k, v in pairs(form) do
                CONFIG[k] = v
            end
            CONFIG.color = form.color
            closeDialog()
        elseif id == 4 then
            local provider = providerCombo:get_active_id() or "mymemory"
            if provider ~= "llm" then
                statusLabel:set_text(TEXT().testNoLlm)
                return
            end
            local base = trim(baseEntry:get_text())
            local model = trim(modelEntry:get_text())
            local key = trim(keyEntry:get_text())
            if key == "" then
                statusLabel:set_text(TEXT().testFail .. TEXT().errKey)
                return
            elseif base == "" or not base:match("^https?://") then
                statusLabel:set_text(TEXT().testFail .. TEXT().errBase)
                return
            elseif model == "" then
                statusLabel:set_text(TEXT().testFail .. TEXT().errModel)
                return
            end
            local cfg = shallowCopy(CONFIG)
            cfg.provider = "llm"
            cfg.llmBaseUrl = base
            cfg.llmModel = model
            cfg.llmApiKey = key
            local target = trim(targetEntry:get_text())
            if target ~= "" then
                cfg.targetLang = target
            end
            statusLabel:set_text(TEXT().testing)
            if testButton then
                pcall(function()
                    testButton:set_sensitive(false)
                end)
            end
            local done = false
            translateWithLLM("Hello", function(okT, translated, _langpair, errT)
                if done then
                    return
                end
                done = true
                if M._settingsDialog ~= dlg then
                    return
                end
                if testButton then
                    pcall(function()
                        testButton:set_sensitive(true)
                    end)
                end
                if okT then
                    statusLabel:set_text(TEXT().testOk .. tostring(translated))
                else
                    statusLabel:set_text(TEXT().testFail .. tostring(errT))
                end
            end, cfg)
        elseif id == 5 then
            local shown = false
            pcall(function()
                shown = helpLabel:get_visible()
            end)
            pcall(function()
                helpLabel:set_visible(not shown)
            end)
            if helpButton then
                pcall(function()
                    helpButton:set_label(shown and TEXT().helpButton or TEXT().helpHideButton)
                end)
            end
        elseif id == 3 or id == -4 or id == -6 then
            closeDialog()
        end
    end, nil, false)
    dlg.on_delete_event:connect(function()
        closeDialog()
        return false
    end, nil, false)

    M._settingsDialog = dlg
    dlg:show_all()
    pcall(function()
        dlg:present()
    end)
end

-- ===== Main click handler =====

local function handleTranslateClick()
    if M._busy then
        return
    end
    local text = nil
    -- 1. Geometry must be captured before the copy button clears the selection.
    local anchor = selectionAnchor()
    -- 2. Trigger the popup's own Copy button: copies the PDF selection to the
    --    clipboard and closes the popup / clears the selection.
    local copyBtn = M._copyButton
    if not copyBtn then
        showError(TEXT().msgNoText)
        return
    end
    local okCopy = pcall(function()
        copyBtn:clicked()
    end)
    if okCopy then
        local okClip, clipText = pcall(function()
            local display = Gdk.Display.get_default()
            local clip = Gtk.Clipboard.get_default(display)
            return clip:wait_for_text()
        end)
        if okClip and type(clipText) == "string" then
            text = trim(clipText)
        end
    end
    if not text or text == "" then
        showError(TEXT().msgNoText)
        return
    end
    if not anchor then
        showError(TEXT().msgNoRect)
        return
    end

    -- 3. Translate and insert asynchronously.
    M._busy = true
    local button = M._translateButton
    if button then
        pcall(function()
            button:set_sensitive(false)
            button:set_label("…")
        end)
    end
    local function finish()
        M._busy = false
        if button then
            pcall(function()
                button:set_label(TEXT().buttonLabel)
                button:set_sensitive(true)
            end)
        end
    end

    local source = cleanSourceText(text)
    translateAny(source, function(ok, translated, langpair, err)
        if not ok then
            finish()
            showError(TEXT().msgErrPrefix .. tostring(err))
            return
        end
        if CONFIG.autoInsert == false then
            finish()
            showPreviewDialog(translated, anchor, langpair, text)
        else
            insertTranslation(translated, langpair, anchor, text, function(okIns, errIns)
                finish()
                if not okIns then
                    showError(TEXT().msgInsertPrefix .. tostring(errIns))
                end
            end)
        end
    end)
end

-- ===== Widget tree helpers =====

local function findWidgetByName(widget, target, depth, hits)
    if not widget or depth > 40 then
        return
    end
    local okName, name = pcall(function()
        return widget:get_name()
    end)
    if okName and type(name) == "string" and name == target then
        hits[#hits + 1] = widget
    end
    local okChildren, children = pcall(function()
        return widget:get_children()
    end)
    if okChildren and type(children) == "table" then
        for _, child in ipairs(children) do
            findWidgetByName(child, target, depth + 1, hits)
        end
    end
end

local function findCanvasWidget(widget, depth)
    if not widget or depth > 40 then
        return nil
    end
    local okName, name = pcall(tostring, widget)
    if okName and type(name) == "string" and name:find("GtkXournal", 1, true) then
        return widget
    end
    local okChildren, children = pcall(function()
        return widget:get_children()
    end)
    if okChildren and type(children) == "table" then
        for _, child in ipairs(children) do
            local found = findCanvasWidget(child, depth + 1)
            if found then
                return found
            end
        end
    end
    return nil
end

local function looksLikeCopyTooltip(tip)
    if type(tip) ~= "string" then
        return false
    end
    local lower = tip:lower()
    return lower:find("copy", 1, true) ~= nil or tip:find("复制", 1, true) ~= nil
        or tip:find("拷贝", 1, true) ~= nil
end

local function findCopyButton(grid)
    local ok, children = pcall(function()
        return grid:get_children()
    end)
    if not ok or type(children) ~= "table" then
        return nil
    end
    local fallback = nil
    for i, child in ipairs(children) do
        if i == 1 or tostring(child):find("Gtk.Button", 1, true) then
            fallback = child
        end
        local okTip, tip = pcall(function()
            return child:get_tooltip_text()
        end)
        if okTip and looksLikeCopyTooltip(tip) then
            return child
        end
    end
    -- Tooltip order in the grid is not guaranteed; the Copy button is the
    -- last child in Xournal++ 1.3.8, so use it as a fallback.
    if type(children) == "table" and #children > 0 then
        local last = children[#children]
        if tostring(last):find("Gtk.Button", 1, true) then
            return last
        end
    end
    return fallback
end

local function injectButton(grid)
    local btn = Gtk.Button.new_with_label(TEXT().buttonLabel)
    btn:set_tooltip_text(TEXT().buttonTooltip)
    pcall(function()
        btn:set_hexpand(true)
    end)
    grid:attach(btn, 0, 3, 3, 1)
    btn:show_all()
    btn.on_clicked:connect(function()
        pcall(handleTranslateClick)
    end, nil, false)
    M._translateButton = btn
    M._copyButton = findCopyButton(grid)
    M._grid = grid
    M._injected = true
end

local function collectNumbers(...)
    local nums = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if type(v) == "number" then
            nums[#nums + 1] = v
        end
    end
    return nums
end

-- GtkGestureMultiPress::pressed(gesture, n_press, x, y)
local function onSelectionPressed(...)
    if not currentToolIsPdfSelect() then
        M._pendingPress = nil
        return
    end
    local nums = collectNumbers(...)
    local nPress, x, y
    if #nums >= 3 then
        nPress, x, y = nums[1], nums[2], nums[3]
    elseif #nums == 2 then
        nPress, x, y = 1, nums[1], nums[2]
    end
    if x and y then
        M._pendingPress = { nPress = nPress or 1, x = x, y = y }
    end
end

-- GtkGestureMultiPress::released(gesture, n_press, x, y)
local function onSelectionReleased(...)
    local press = M._pendingPress
    if not press or not currentToolIsPdfSelect() then
        M._pendingPress = nil
        return
    end
    local nums = collectNumbers(...)
    local nPress, x, y
    if #nums >= 3 then
        nPress, x, y = nums[1], nums[2], nums[3]
    elseif #nums == 2 then
        nPress, x, y = nil, nums[1], nums[2]
    end
    M._pendingPress = nil
    if not x or not y then
        return
    end
    local dx = x - press.x
    local dy = y - press.y
    if dx * dx + dy * dy >= 9 then
        M._selectionRect = { x1 = press.x, y1 = press.y, x2 = x, y2 = y }
    elseif (nPress or press.nPress or 1) >= 2 then
        -- double/triple click selects a word/line at the clicked point
        M._selectionRect = { x1 = press.x, y1 = press.y, x2 = x, y2 = y }
    end
end

local function attachSelectionTracker(canvas)
    local gesture = Gtk.GestureMultiPress.new(canvas)
    gesture:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
    pcall(function()
        gesture:set_button(1)
    end)
    gesture.on_pressed:connect(onSelectionPressed, nil, false)
    gesture.on_released:connect(onSelectionReleased, nil, false)
    M._selectionGesture = gesture
end

-- ===== Initialization =====

function initUi()
    if M._started then
        return
    end
    M._started = true
    M._language = detectLanguage()
    loadConfig()

    -- Single menu entry per plugin: settings dialog with built-in help panel.
    if app and type(app.registerUi) == "function" then
        pcall(app.registerUi, {
            menu = TEXT().menuSettings,
            callback = "pdfTranslateSettings",
        })
    end

    local okLgi, lgi = pcall(require, "LuaGObject")
    if not okLgi or type(lgi) ~= "table" then
        M._lastError = "LuaGObject unavailable"
        return
    end
    local okGio, gioMod = pcall(lgi.require, "Gio", "2.0")
    local okGtk, gtkMod = pcall(lgi.require, "Gtk", "3.0")
    local okGdk, gdkMod = pcall(lgi.require, "Gdk", "3.0")
    local okGl, glibMod = pcall(lgi.require, "GLib", "2.0")
    if not (okGio and okGtk and okGdk and okGl and gioMod and gtkMod and gdkMod and glibMod) then
        M._lastError = "LuaGObject modules unavailable"
        return
    end
    -- Upvalues used by the rest of the handlers.
    Gio, Gtk, Gdk, GLib = gioMod, gtkMod, gdkMod, glibMod

    local okApp, gapp = pcall(function()
        return Gio.Application.get_default()
    end)
    if not okApp or not gapp then
        M._lastError = "GtkApplication not available"
        return
    end

    local attempts = 0
    local function poll()
        attempts = attempts + 1
        local okWins, wins = pcall(function()
            return gapp:get_windows()
        end)
        local win = okWins and type(wins) == "table" and wins[1] or nil
        if not win then
            return attempts < 100
        end
        M._window = win

        -- 1. Inject the button into the PDF floating toolbox grid (once).
        if not M._injected then
            local hits = {}
            pcall(findWidgetByName, win, "pdfFloatingToolGrid", 0, hits)
            local grid = hits[1]
            if grid then
                local okInj, errInj = pcall(injectButton, grid)
                if not okInj then
                    M._lastError = "inject failed: " .. tostring(errInj)
                end
            end
        end

        -- 2. Track selection drags on the canvas (once).
        if not M._canvas then
            local okCanvas, canvas = pcall(findCanvasWidget, win, 0)
            if okCanvas and canvas then
                M._canvas = canvas
                local okTr, errTr = pcall(attachSelectionTracker, canvas)
                if not okTr then
                    M._lastError = "selection tracker failed: " .. tostring(errTr)
                end
            end
        end

        if M._injected and M._canvas then
            return false
        end
        return attempts < 100
    end

    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 200, function()
        local ok, cont = pcall(poll)
        if not ok then
            M._lastError = "poll failed: " .. tostring(cont)
            return false
        end
        return cont == true
    end)
end
