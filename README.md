# Antigravity 中文汉化自动更新适配器（免 Node.js + 全局 Skill）

为上游社区项目 **[antigravity-cn-community/Antigravity-Chinese-Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization)** 打造的 Windows **免 Node.js 联网自动更新器** 与 **Antigravity 全局 Skill**。

解决两个痛点：
1. **没装 Node.js 也能在线拉取新版本**：纯 Windows PowerShell 5.1+ 实现，直接通过 GitHub Releases Atom + `expanded_assets` 拉取匹配当前客户端版本的最新汉化包（绕开 `api.github.com` 匿名限流）。
2. **装好 Skill 后，一句话自动更新**：以后每次 Antigravity 官方更新，不需要再手动贴 GitHub 仓库链接，只要在任意对话说一句“**帮我更新汉化**”，智能体会自动完成版本核对、预下载校验、备份原版并通过 Windows 任务计划程序（`/IT` 交互模式）安全替换并重启。

---

## 核心安全特性

- **严格防白屏门禁**：直接解析本地与下载的 `app.asar` 内部 `package.json` 版本号，**仅当版本号完全匹配时才允许替换**（兼容同版本热修如 `v2.38.0.1` -> `v2.38.0`）。
- **SHA-256 + 汉化指纹双重校验**：比对 GitHub Release 页面公布的 `sha256` 摘要，并校验补丁内汉化引擎指纹。
- **纯净原版备份保护**：仅在当前 `app.asar` 为官方英文原版时生成/刷新 `app.asar.bak`，绝不用汉化包污染原版备份；支持一键 `R` 还原英文原版。
- **无痛分离重启**：在 Antigravity 对话内触发更新时，先完成下载与校验，再通过 `schtasks /Create ... /IT` 延迟 2 秒安全关闭、替换并在当前桌面会话自动重启，结束后自动清理临时任务。

---

## 使用方式

### 方式一：双击联网自动更新（免 Node.js / 免 Git）

1. 下载本仓库并解压到任意目录。
2. 双击 **`自动检测并更新汉化.bat`**：
   - 直接按 **`回车`**：自动检测本机 Antigravity 版本，联网拉取对应汉化包并安全更新；
   - 输入 **`C`**：仅只读检查当前版本、汉化状态与社区最新匹配版本；
   - 输入 **`R`**：从纯净 `app.asar.bak` 一键还原官方英文原版。

### 方式二：安装为 Antigravity 全局 Skill（推荐）

1. 双击 **`install-skill.bat`**，脚本会自动把 Skill 安装到：
   `%USERPROFILE%\.gemini\config\skills\antigravity-cn-localization\`
2. 重开一个 Antigravity 对话，以后每次官方更新后只需说一句：
   - **“帮我更新汉化”**
   - **“检查汉化状态”**

---

## 命令行调用（PowerShell）

```powershell
# 只读检查状态（退出码: 0=已是最新汉化, 10=有匹配更新可安装, 20=版本尚未匹配）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode check

# 交互式联网更新
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode update

# 分离式后台更新（供 Antigravity 智能体在自身运行时调用）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode detached-update

# 一键还原官方英文原版
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode restore
```

---

## 致谢与许可

- 本项目为自动化适配与安装脚本，汉化核心引擎与补丁包均来自上游开源项目 [Antigravity-Chinese-Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization)。
- 采用 [MIT License](LICENSE) 开源。
