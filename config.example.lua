-- Optional configuration for PdfTranslate.
--
-- The recommended way to change settings is the plugin menu:
--   PdfTranslate: Settings & Help...
-- It writes `preferences.lua` in this folder, which overrides this file.
-- This hand-written `config.lua` is still supported as a lower-priority layer
-- (defaults -> config.lua -> preferences.lua). Both files are ignored by git.

return {
    -- Translation engine: "mymemory" (free, no key) or "llm"
    -- (any OpenAI-compatible /chat/completions API).
    provider = "mymemory",

    -- Target language. Default: Simplified Chinese.
    -- Selected text that already contains Chinese is translated to English.
    targetLang = "zh-CN",
    -- "auto" or an explicit pair such as "en|ja".
    langpair = "auto",

    -- LLM settings (used when provider = "llm").
    -- Works with DeepSeek, OpenAI, SiliconFlow, Qwen and other compatible APIs.
    llmBaseUrl = "https://api.deepseek.com/v1",
    llmModel = "deepseek-flash",
    llmApiKey = "",            -- keep empty here; enter it in the Settings dialog
    llmTimeoutSec = 60,
    llmMaxInputChars = 12000,  -- long selections are rejected instead of truncated

    -- Insertion behaviour.
    autoInsert = true,         -- false = show a preview; insert / copy / close
    -- "below"    = directly below the selected text, left-aligned with it
    -- "pageLeft" = page left margin, still vertically below the selection
    positionMode = "below",
    pageMarginLeft = 28,       -- left margin used only by "pageLeft"
    gap = 10,                  -- manual-mode distance below the selection (auto mode computes it)
    rightMargin = 28,          -- kept free on the right when wrapping lines

    -- Style of the inserted translation.
    -- fontName = "" / fontSize = 0 enables auto-fit: the size and gap are
    -- estimated from the selected text's line height/spacing and width.
    fontName = "",             -- e.g. "Microsoft YaHei"
    fontSize = 0,              -- 0 = auto-fit; e.g. 12 = manual size (6..72 in the dialog)
    autoFontScale = 0.85,      -- auto translation size relative to the estimated source font
    color = nil,               -- e.g. 0x1A73E8
    lineHeightFactor = 1.35,

    -- MyMemory network options (ignored when provider = "llm").
    timeoutSec = 10,
    maxChunkBytes = 450,       -- MyMemory accepts at most 500 bytes per request

    -- curl executable used for HTTPS requests (bundled with Windows 10/11).
    curlPath = "C:////Windows////System32////curl.exe",
}
