# PdfTranslate — PDF text translation plugin for Xournal++

[简体中文](./README.md) | **English**

Adds a **"译"** (Translate) button to the bottom of Xournal++'s PDF text selection popup. It translates the selected PDF text and inserts the translation below the selection, automatically matching the font size and position to the selection.

| Item | Details |
| --- | --- |
| Plugin version | `0.3.2` |
| Tested with | Xournal++ `1.3.8` (uses bundled Lua 5.5 + LuaGObject) |
| Tested environment | **Windows 11 only**; other systems and versions are untested |
| License | [MIT](./LICENSE) |

> This is a standalone repository, independent of the shortcut plugin [ExcalidrawKeys](https://gitee.com/jiabin1107/xournalpp-excalidraw-keybinds). With ExcalidrawKeys installed you can press `W` to pick the Select Linear PDF Text tool; without it, pick the PDF text tool from the toolbar.

## Features

- Appends a full-width **"译"** button to the bottom of Xournal++'s built-in **PDF text selection popup** (Copy / Highlight / Underline / Strikethrough / Toggle linear vs. rectangular selection);
- **Two translation engines**: free MyMemory (no key) or an **OpenAI-compatible LLM API** (DeepSeek, OpenAI, SiliconFlow, Qwen, ...), configured from the plugin menu (Base URL / model / API key);
- **Auto-fit size and position (default)**: estimates the source font size from the selection rectangle's height, line count, line spacing and text width; the translation defaults to about **85%** of that size and sits close below the selection (gap about 1.5–4 pt) so it does not look oversized or collide with the next PDF line; double/triple-click word selections are also placed below that line;
- **Optional insertion**: by default the translation is inserted directly; with "auto insert" off a preview appears first and you choose **Insert into page / Copy / Close**;
- **Selectable position**: default **below the selected text** (left-aligned with the selection); optionally the **page left margin** (still vertically below the selection). The left margin only applies in "Page left margin" mode;
- **Manual style**: untick "Auto-fit" to set font (installed families), size, colour (`#RRGGBB`) and gap manually;
- **Single menu entry**: the plugin menu contains only **"PdfTranslate: Settings & Help..."**; the settings dialog has a **Help / Hide help** button that expands or collapses the built-in usage notes;
- Direction is detected automatically: English → target language (Simplified Chinese by default), or Chinese → English when the selected text already contains Chinese and the target is Chinese;
- **Auto-select after insertion**: once inserted, the plugin switches to the Select Object tool and selects the new translation (all lines together) so you can drag or resize it immediately;
- The whole translation is one undo group (`Ctrl+Z` once).

## Installation

Place this repository in the plugins directory with the plugin folder named `PdfTranslate`, so the layout is `plugins/PdfTranslate/plugin.ini` and `plugins/PdfTranslate/main.lua`:

```powershell
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\xournalpp\plugins" | Out-Null
git clone https://gitee.com/jiabin1107/xournalpp-pdf-translate "$env:LOCALAPPDATA\xournalpp\plugins\PdfTranslate"
```

Alternatively download the ZIP, extract it and copy `plugin.ini`, `main.lua` and `config.example.lua` from the repository root into `%LOCALAPPDATA%\xournalpp\plugins\PdfTranslate\`.

Then **fully quit and restart Xournal++**, and make sure `PdfTranslate` is enabled in **Plugins -> Plugin Manager**.

## Usage

1. On a page with a PDF background, pick the **Select Linear PDF Text** tool (press `W` if ExcalidrawKeys is installed, or use the toolbar tool) and drag-select the text;
2. Click the **"译"** button at the bottom of the popup;
3. After a second or two the translation appears below the selected text with its size and position fitted to the selection, and is automatically selected with the Select Object tool so you can fine-tune its position. If auto insert is off, preview first and decide whether to insert.

## LLM settings

1. Open **Plugins -> PdfTranslate: Settings & Help...** (the **Help** button at the bottom expands the built-in usage notes);
2. Choose **LLM (OpenAI-compatible)** as the engine and fill in:
   - **Base URL**: default `https://api.deepseek.com/v1` (the plugin appends `/chat/completions`; a full endpoint works too);
   - **Model**: default `deepseek-flash` (DeepSeek's current model; the old `deepseek-chat` alias is retired); requests to `api.deepseek.com` automatically send `thinking: {"type": "disabled"}` so translation stays fast and cheap;
   - **API key**: masked entry with a "Show" checkbox;
   - **Target language**: default `zh-CN`, e.g. `en`, `ja`;
3. Optionally click **Test connection** — the returned translation or the error is shown inside the dialog;
4. Adjust "auto insert", position, and "Auto-fit size & position / manual style" as needed, then click **Save** — applied immediately, no restart required.

> **API key security**: the key is stored only in the local `preferences.lua` (plain text, ignored by `.gitignore`, never committed). Requests pass the key through a temporary curl config file, so it does not appear on the process command line, and the file is deleted when the request finishes.

## Configuration

Precedence: `defaults -> config.lua (hand-written, optional) -> preferences.lua (written by the settings dialog, highest priority)`.

- Prefer the settings dialog: it writes `preferences.lua` and never rewrites your `config.lua`;
- Both files are ignored by `.gitignore` and never committed;
- Field reference: [`config.example.lua`](./config.example.lua) (`provider`, `llmBaseUrl`, `llmModel`, `llmApiKey`, `autoInsert`, `positionMode`, `fontName`/`fontSize`/`color`, `autoFontScale`, ...);
- Auto-fit is active when `fontSize = 0` and `fontName = ""`; `autoFontScale` controls the translation size relative to the estimated source size (default `0.85`).

## Notes & limitations

- **MyMemory**: free key-less public API (unofficial), about 5000 characters/day anonymously, max ~500 bytes per request (chunked by sentences); quota errors or failures show a dialog and leave the document untouched;
- **LLM**: the whole selection is sent in one request; if it exceeds `llmMaxInputChars` (12000 by default) you are asked to select a shorter passage — it is never silently truncated. API errors (invalid key, insufficient balance, ...) are shown with the returned message;
- **How the selected text is obtained**: Xournal++ does not expose the PDF selection's text or bounds to plugins, so the plugin triggers the popup's own Copy button and reads the clipboard. Clicking "译" therefore **closes the popup and clears the selection** (expected side effect);
- **Auto-fit estimation**: the source font size is estimated from the selection rectangle and the copied text's line count/width (the smaller of the height-based and width-based estimates). It is approximate; dragging far beyond the text may overestimate it, in which case adjust `autoFontScale` in `config.lua` or turn off auto-fit and pick a manual size;
- **Layout**: text elements are single-line, so the translation is wrapped and inserted as several annotations; Xournal++ text has no bold/italic;
- **Requires a page with a PDF background**; encrypted PDFs are not supported;
- **Position mapping**: selection-to-page conversion replicates `Layout::layoutPages()` of Xournal++ 1.3.8 and supports the default single-column / grid layouts; paired pages or unlimited scrolling may be off;
- **Version dependency**: relies on Xournal++ 1.3.8 widget names (`pdfFloatingToolGrid`, ...), `app.addTexts` and `Gtk.Dialog`; only **Windows 11 + Xournal++ 1.3.8** has been tested.

## License

[MIT](./LICENSE)
