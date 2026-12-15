---
name: antigravity-cn-localization
description: >-
  Check, safely update, or restore Chinese localization for the local Antigravity
  desktop client using upstream releases from
  antigravity-cn-community/Antigravity-Chinese-Localization. Supports dual-engine
  updating (exact official prebuilt release first, plus zero-Node.js local dynamic
  ASAR injection fallback when the client is newer than the latest community release).
  Use this skill whenever the user asks to update Antigravity Chinese localization
  ("更新汉化", "升级汉化", "检查汉化", "汉化补丁", "还原英文原版").
---

# Antigravity 中文汉化双引擎自动更新

本 Skill 用于在 Windows 上自动检查、安全更新或还原 Google Antigravity 的中文汉化补丁（上游仓库：`antigravity-cn-community/Antigravity-Chinese-Localization`），全程纯 PowerShell 5.1+（免 Node.js、免 Git）。

## 双引擎策略

1. **引擎 1（正式预制包优先）**：上游已发布与本机客户端完全匹配的 Release → 直接下载校验好的 `app.asar.ready` 替换。
2. **引擎 2（本地动态注入兜底）**：官方客户端刚升级、社区尚未发对应预制包时 → 自动从社区最新 Release 提取已编译校验的 DOM 翻译引擎与词库，**直接注入本机原版 `app.asar` 的 `dist/preload.js` 并重新计算偏移与 SHA-256 integrity 块打包**（程序本体 100% 保持最新原版，绝不跨版本降级，不白屏）；待社区发布正式包后，再次运行即可一键无缝升级为满血正式版。

## 标准执行步骤

脚本位置：[auto-localize.ps1](./scripts/auto-localize.ps1)

### 1. 检查当前状态（只读，任何操作前必做）

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\skills\antigravity-cn-localization\scripts\auto-localize.ps1" -Mode check
```

根据退出码处理：
- **退出码 `0`**：本机已是当前可用最新汉化（正式预制版或最新词库动态注入版），直接汇报状态并停止，不要重启客户端。
- **退出码 `10`**：存在完全匹配的**正式预制包**（首次安装、热修升级、或从动态版升级到正式版）→ 进入第 2 步。
- **退出码 `11`**：社区尚未发布同版本正式包，但可执行**引擎 2 本地动态注入汉化** → 进入第 2 步（并在回复中说明本次使用的是“基于社区最新词库的本地动态注入”）。
- **退出码 `20`**：启用了 `-NoDynamicFallback` 且无匹配正式包 → 停止并告知用户。

### 2. 安全更新汉化（分离任务，自动重启）

因为智能体正在 Antigravity 内运行，**必须使用 `-Mode detached-update`**，不要在当前会话内直接 `taskkill`：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\skills\antigravity-cn-localization\scripts\auto-localize.ps1" -Mode detached-update
```

该模式会先在 Antigravity 正常运行期间完成下载/动态打包与全量校验（校验失败则绝不关闭客户端），全部通过后通过 Windows 任务计划程序交互模式（`schtasks /Create ... /IT` + `schtasks /Run`）延迟 2 秒关闭客户端、保护纯净英文原版备份 `app.asar.bak`、原子替换 `app.asar` 并在当前桌面会话重启，日志写入 `%LOCALAPPDATA%\AntigravityCnUpdater\last-update.log`。

### 3. 还原英文原版（仅在用户明确要求时）

提醒用户保存未保存的工作，可运行 `-Mode restore` 或双击 `自动检测并更新汉化.bat` 选择 `R`。
