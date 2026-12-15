# Antigravity 中文汉化双引擎自动更新器（免 Node.js + 全局 Skill）

为上游社区项目 **[antigravity-cn-community/Antigravity-Chinese-Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization)** 打造的 Windows **免 Node.js 双引擎自动汉化更新器** 与 **Antigravity 全局 Skill**。

## 解决三大核心痛点

1. **没装 Node.js / Git 也能联网更新**：纯 Windows PowerShell 5.1+ (.NET) 实现，通过 GitHub Releases Atom + `expanded_assets` 拉取补丁（天然绕开 `api.github.com` 匿名限流）。
2. **官方刚发新版、社区还没出预制包也能立刻汉化（v2.0 双引擎）**：
   - **引擎 1（正式预制包优先）**：上游已发布与本机完全匹配的 Release 时，直接下载校验后的 `app.asar.ready` 安装。
   - **引擎 2（本地动态注入兜底）**：当本机客户端领先于社区版本（例如官方刚升到 `v2.41.0` 而社区最新为 `v2.40.0`）时，**绝不拿旧版整包覆盖导致白屏**，而是自动从社区最新 Release 提取已编译好的 DOM 翻译引擎与 6,400+ 词库，**无损注入你本机原版 `app.asar` 的 `dist/preload.js`**，重新计算 ASAR 偏移与 SHA-256 `integrity` 块并打包出专属于你当前版本的汉化包！
   - 待社区后续发布正式匹配包后，再次运行会自动识别并一键无缝升级为满血正式版。
3. **装好 Skill 后，一句话全自动更新**：以后每次 Antigravity 更新完，只需在任意对话说一句“**帮我更新汉化**”，无需再发仓库链接或手动贴指令。

---

## 核心安全特性

- **零跨版本白屏**：引擎 1 严格核对内部 `package.json` 版本号；引擎 2 100% 保留你本机原版客户端代码，仅注入经过上游 CI 测试的渲染层 DOM 翻译脚本。
- **ASAR 完整性校验与重建**：纯 PowerShell/.NET 原生解析并重建 ASAR 头部与 `integrity`（SHA-256 + 4MiB 分块哈希），打包后自动回读校验版本号与汉化指纹。
- **纯净原版备份保护**：仅在当前 `app.asar` 为官方英文原版时生成/刷新 `app.asar.bak`，绝不用汉化包污染原版备份；支持一键 `R` 随时还原官方英文原版。
- **无痛分离重启与日志**：在 Antigravity 内触发更新时，先在后台完成下载/动态打包与校验，再通过 Windows 任务计划程序（`schtasks /Create ... /IT`）离线关闭、原子替换并自动重启，执行日志保存在 `%LOCALAPPDATA%\AntigravityCnUpdater\last-update.log`。

---

## 使用方式

### 方式一：双击联网自动更新（免 Node.js / 免 Git）

1. 下载本仓库并解压到任意目录。
2. 双击 **`自动检测并更新汉化.bat`**：
   - 直接按 **`回车`**：自动检测本机版本，优先拉取匹配正式包；社区未发新版时自动启用引擎 2 本地动态注入汉化；
   - 输入 **`C`**：仅只读检查当前版本、汉化状态与上游最新版本；
   - 输入 **`R`**：从纯净 `app.asar.bak` 一键还原官方英文原版。

### 方式二：安装为 Antigravity 全局 Skill（推荐）

1. 双击 **`install-skill.bat`**，将 Skill 自动安装到：
   `%USERPROFILE%\.gemini\config\skills\antigravity-cn-localization\`
2. 重开一个 Antigravity 对话，以后只需说一句：
   - **“帮我更新汉化”**
   - **“检查汉化状态”**

---

## 命令行参数（PowerShell）

```powershell
# 只读检查状态（退出码: 0=已是最新, 10=有正式预制包可安装/升级, 11=可用引擎2本地动态注入, 20=严格模式下无匹配包）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode check

# 交互式双引擎更新（预制包优先，未匹配时自动本地动态注入）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode update

# 严格仅使用正式预制包（禁用引擎 2 动态注入兜底）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode update -NoDynamicFallback

# 分离式后台更新（供 Antigravity 智能体在自身运行时调用）
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode detached-update

# 一键还原官方英文原版
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\auto-localize.ps1 -Mode restore
```

---

## 更新日志 (Changelog)

### v2.0.0 (2026-12-15)
- **新增引擎 2（纯 PowerShell 本地动态注入兜底）**：当官方 Antigravity 客户端版本领先于社区最新 Release（如 `v2.41.0` vs `v2.40.0`）时，自动从社区最新 Release 提取已编译的 DOM 翻译引擎与词库，无损注入本机原版 `app.asar` 并重建 ASAR 偏移与 SHA-256 `integrity` 块，实现“零等待、免 Node.js、不降级不白屏”即时汉化；社区发布正式版后自动识别并支持一键无缝升级。
- **加固分离式更新（`detached-update`）**：改为先预下载/预构建并校验，后台任务走纯离线 `apply-cached` 模式、等待进程完全退出并写入 `last-update.log`。
- **修复 Windows PowerShell 5.1 兼容性**：修复 `language_server.exe` 未运行时 `taskkill` 触发 `NativeCommandError` 导致替换中断的问题。

### v1.0.0 (2026-12-15)
- 首个公开版本：实现免 Node.js 的 GitHub Releases Atom + `expanded_assets` 联网拉取、SHA-256 与 ASAR 版本门禁、纯净备份还原及 Antigravity 全局 Skill。

---

## 致谢与许可

- 本项目为自动化适配与双引擎安装工具，汉化核心引擎与词典均来自上游开源项目 [Antigravity-Chinese-Localization](https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization)。
- 采用 [MIT License](LICENSE) 开源。
