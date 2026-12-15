---
name: antigravity-cn-localization
description: >-
  Check, safely update, or restore Chinese localization for the local Antigravity
  desktop client using upstream releases from
  antigravity-cn-community/Antigravity-Chinese-Localization. Use this skill whenever
  the user asks to update Antigravity Chinese localization ("更新汉化", "升级汉化",
  "检查汉化", "汉化补丁", "还原英文原版") without needing to paste the repo URL.
---

# Antigravity 中文汉化自动适配与安全更新

本 Skill 用于在 Windows 上自动检查、安全更新或还原 Google Antigravity 的中文汉化补丁（上游仓库：`antigravity-cn-community/Antigravity-Chinese-Localization`），无需安装 Node.js 或 Git，且严格执行版本匹配门禁以防白屏。

## 何时触发

当用户提出以下任一需求时触发本 Skill：
- “帮我更新汉化” / “升级汉化” / “重新汉化”
- “检查汉化状态” / “看看有没有新汉化”
- “还原 Antigravity 英文原版”

## 标准执行步骤

脚本位置：[auto-localize.ps1](./scripts/auto-localize.ps1)（与本 `SKILL.md` 同目录的 `scripts/` 下）。

### 1. 检查当前状态（只读，任何操作前必做）

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\skills\antigravity-cn-localization\scripts\auto-localize.ps1" -Mode check
```

根据输出和退出码判断：
- **退出码 `0`**：当前已安装与本机版本完全匹配的最新汉化包，直接告知用户“已是最新汉化，无需重复安装”并停止。
- **退出码 `20`**：上游尚未发布与当前客户端版本完全匹配的 Release（例如客户端刚升级而社区补丁尚未跟进）。**立即停止**，告知用户当前客户端版本和社区最新版本，严禁跨版本覆盖（会导致白屏）。
- **退出码 `10`**：存在与当前客户端版本完全匹配的汉化包（首次安装或同版本热修升级），进入第 2 步。

### 2. 安全更新汉化（分离任务，自动重启）

因为智能体正在 Antigravity 内运行，**必须使用 `-Mode detached-update`**，不要直接在本会话内 `taskkill` 杀掉自身：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\skills\antigravity-cn-localization\scripts\auto-localize.ps1" -Mode detached-update
```

该模式会自动完成以下安全流程：
1. 先联网下载匹配的 `app.asar.ready` / `app.asar` 到 `%LOCALAPPDATA%\AntigravityCnUpdater\downloads\`；
2. 校验 GitHub Release 的 SHA-256、汉化指纹，以及补丁内部 `package.json` 版本与本机客户端完全一致；
3. 全部通过后，通过 Windows 任务计划程序交互模式（`schtasks /Create ... /IT` + `schtasks /Run`）延迟 2 秒关闭 Antigravity、保留纯净原版备份 `app.asar.bak`、原子替换 `app.asar`、在当前桌面会话重启 Antigravity，并在末尾自动清理临时任务与脚本。

执行成功后，提醒用户保存未保存的编辑，Antigravity 将在约 2 秒后自动重启完成汉化。

### 3. 还原英文原版（仅在用户明确要求时）

提醒用户保存未保存的工作，然后告知用户也可直接运行 `restore` 模式或在桌面双击 `自动检测并更新汉化.bat` 选择 `R` 还原。
