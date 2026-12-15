@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"

set "SRC_SKILL=%~dp0skill\antigravity-cn-localization"
set "SRC_SCRIPT=%~dp0scripts\auto-localize.ps1"
set "DST_SKILL=%USERPROFILE%\.gemini\config\skills\antigravity-cn-localization"

if not exist "%SRC_SKILL%\SKILL.md" (
  echo [错误] 未找到 Skill 源文件: %SRC_SKILL%\SKILL.md
  pause
  exit /b 1
)

if not exist "%DST_SKILL%\scripts" mkdir "%DST_SKILL%\scripts"
copy /Y "%SRC_SKILL%\SKILL.md" "%DST_SKILL%\SKILL.md" >nul
copy /Y "%SRC_SCRIPT%" "%DST_SKILL%\scripts\auto-localize.ps1" >nul

echo =======================================================
echo  [成功] Antigravity 全局汉化更新 Skill 已安装！
echo =======================================================
echo 安装路径: %DST_SKILL%
echo.
echo 以后在 Antigravity 任意新对话中，直接说一句：
echo   “帮我更新汉化” 或 “检查汉化状态”
echo 智能体就会自动核对版本并安全更新，再也不用每次发链接啦！
echo.
pause
endlocal
