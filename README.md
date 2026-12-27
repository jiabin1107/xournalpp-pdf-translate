# PdfTranslate — Xournal++ PDF 选词翻译插件

**简体中文** | [English](./README_EN.md)

在 Xournal++ 的 PDF 文本选择浮窗底部添加一个「译」按钮：翻译选中的 PDF 文字，并按选区自动匹配字号与位置，把译文插入到选区下方。

| 项目 | 说明 |
| --- | --- |
| 插件版本 | `0.3.2` |
| 适配版本 | Xournal++ `1.3.8`（依赖内置 Lua 5.5 + LuaGObject） |
| 实测环境 | **仅 Windows 11**；其他系统与版本尚未测试 |
| 许可证 | [MIT](./LICENSE) |

> 本插件是独立仓库，与快捷键插件 [ExcalidrawKeys](https://gitee.com/jiabin1107/xournalpp-excalidraw-keybinds) 互不依赖；装了 ExcalidrawKeys 可以直接按 `W` 选择线性 PDF 文本，没装也可以从工具栏选择 PDF 文本工具。

## 功能

- 在 Xournal++ 自带的 **PDF 文本选择悬浮小窗**（复制 / 高亮 / 下划线 / 删除线 / 切换线性与矩形选区）底部追加一个整行宽的 **「译」** 按钮；
- **两种翻译引擎**：免费的 MyMemory（免 Key）或 **OpenAI 兼容大模型接口**（DeepSeek、OpenAI、硅基流动、通义等），在插件菜单里配置 Base URL / 模型 / API Key；
- **自动匹配字号与位置（默认）**：根据选区矩形的高度、行数、行距和文字宽度估算原文字号，译文默认为原文字号的约 **85%**，并贴近选区底部（间距约 1.5–4pt），避免默认字号偏大或压到下一行；双击 / 三击选词时也会自动落到该行下方；
- **是否插入可选**：默认翻译后直接插入；关闭「自动插入」后先弹出预览，由你选择 **插入到页面 / 复制 / 关闭**；
- **插入位置可选**：默认在**所选文字正下方**（左对齐选区左边缘）；也可切换为「页面左边距」（纵向仍在选区下方）；左边距只在「页面左边距」模式生效；
- **手动样式**：取消「自动匹配选区字号与位置」后，可手动指定字体（已安装字体列表）、字号、颜色（`#RRGGBB`）与间距；
- **单一菜单入口**：插件菜单只有 **「PdfTranslate：设置与说明…」**，设置窗口操作区提供 **「使用说明 / 收起说明」** 展开或收起内置帮助；
- 自动判断翻译方向：英文 → 目标语言（默认简体中文）；选中文字含中文且目标为中文时 → 英文；
- **插入后自动选中**：译文插入完成后自动切换到「选择对象」工具，并选中刚插入的译文（多行整组选中），可直接拖动调整位置或缩放；
- 整段译文为同一个撤销组，`Ctrl+Z` 一次撤销。

## 安装

把本仓库放到插件目录，并确保插件文件夹名为 `PdfTranslate`，正确结构为 `plugins/PdfTranslate/plugin.ini` 与 `plugins/PdfTranslate/main.lua`：

```powershell
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\xournalpp\plugins" | Out-Null
git clone https://gitee.com/jiabin1107/xournalpp-pdf-translate "$env:LOCALAPPDATA\xournalpp\plugins\PdfTranslate"
```

也可以下载 ZIP 解压后，把根目录下的 `plugin.ini`、`main.lua`、`config.example.lua` 放进 `%LOCALAPPDATA%\xournalpp\plugins\PdfTranslate\`。

然后**完全退出并重新启动 Xournal++**；在「插件 → 插件管理器」确认 `PdfTranslate` 已启用。

## 使用步骤

1. 打开带 PDF 背景的页面，选「选择线性 PDF 文本」工具（装了 ExcalidrawKeys 时按 `W`，或用工具栏里的工具），拖选要翻译的文字；
2. 出现小浮窗后点击底部 **「译」**；
3. 默认 1–2 秒后译文出现在所选文字正下方，字号与位置自动匹配选区，并自动切到「选择对象」工具选中译文，可直接拖动微调；若关闭了自动插入，会先弹出预览，再选择是否插入。

## 大模型设置

1. 点菜单 **插件 → PdfTranslate：设置与说明…**（窗口底部「使用说明」可展开内置帮助）；
2. 「翻译引擎」选 **大模型（OpenAI 兼容）**，填写：
   - **Base URL**：默认 `https://api.deepseek.com/v1`（填到 `/v1` 即可，插件自动补 `/chat/completions`；直接填完整地址也可以）；
   - **模型**：默认 `deepseek-flash`（DeepSeek 现行模型；旧名 `deepseek-chat` 已下线）；对 `api.deepseek.com` 请求会自动附带 `thinking: {"type": "disabled"}` 关闭思考模式，翻译更快更省；
   - **API Key**：密码框输入，可勾选「显示」核对；
   - **目标语言**：默认 `zh-CN`，可改 `en`、`ja` 等；
3. 可点 **测试连接** 验证，成功会在窗口内显示返回译文；
4. 按需设置「自动插入」「插入位置」「自动匹配选区字号与位置 / 手动样式」，点 **保存** 立即生效，无需重启。

> **API Key 安全**：Key 只保存在本地 `preferences.lua`（明文，已加入 `.gitignore`，不会提交到仓库）；插件发送请求时把 Key 写入临时 curl 配置文件，不出现在进程命令行，请求结束即删除。

## 配置

配置优先级：`默认值 → config.lua（手写，可选）→ preferences.lua（设置窗口生成，优先级最高）`。

- 推荐直接用设置窗口，它会写 `preferences.lua`，不会覆盖你手写的 `config.lua`；
- 两个文件都被 `.gitignore` 忽略，不会提交到仓库；
- 字段说明见 [`config.example.lua`](./config.example.lua)（`provider`、`llmBaseUrl`、`llmModel`、`llmApiKey`、`autoInsert`、`positionMode`、`fontName`/`fontSize`/`color`、`autoFontScale` 等）；
- `fontSize = 0` 且 `fontName = ""` 时启用自动匹配；`autoFontScale` 控制译文相对原文字号的比例（默认 `0.85`）。

## 说明与限制

- **MyMemory**：免 Key 公开接口（非官方），匿名约 5000 字符/天，单次 ≤ 500 字节，插件按句切块；超量或异常会弹窗提示，不改文档；
- **大模型**：选中文本整段一次请求，超过 `llmMaxInputChars`（默认 12000 字符）会提示缩短选区，不静默截断；接口报错（如 Key 无效、余额不足）会显示返回的错误信息；
- **选区文字读取**：Xournal++ 未向插件开放 PDF 选区文本/坐标接口，插件通过触发浮窗自带的「复制」按钮读取剪贴板，因此点击「译」后**小浮窗会关闭、选区会取消**（预期副作用）；
- **自动字号估算**：原文字号由选区矩形与复制文本的行数/宽度估算（取高度估算与宽度估算中较小值），属于近似值；如果拖选区域远大于文字，估算可能偏大，可在 `config.lua` 调整 `autoFontScale` 或关闭自动匹配后手动指定字号；
- **译文排版**：Xournal++ 文本元素是单行的，译文按可用宽度折行成多个文本框；Xournal++ 文本不支持粗体和斜体；
- **仅支持有 PDF 背景的页面**；不支持加密 PDF；
- **定位**：选区→页面坐标换算按 Xournal++ 1.3.8 的 `Layout::layoutPages()` 复算，支持默认单栏 / 网格布局；成对页、无限滚动等特殊布局可能偏差；
- **版本依赖**：依赖 1.3.8 的控件名（`pdfFloatingToolGrid` 等）、`app.addTexts` 与 `Gtk.Dialog`；仅 **Windows 11 + Xournal++ 1.3.8** 实测。

## 许可证

[MIT](./LICENSE)
