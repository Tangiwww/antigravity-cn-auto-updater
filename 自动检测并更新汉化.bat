@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"

title Antigravity 免环境联网自动更新汉化工具

set "PS_SCRIPT=%~dp0scripts\auto-localize.ps1"
if not exist "%PS_SCRIPT%" (
  echo [错误] 未找到核心脚本: %PS_SCRIPT%
  pause
  exit /b 1
)

echo =======================================================
echo   Antigravity 免 Node.js 联网自动更新汉化工具
echo =======================================================
echo.
echo   [回车] 自动检测本机版本，联网拉取匹配汉化并安全更新
echo   [C]    仅检查状态（只读，不改动任何文件）
echo   [R]    还原官方英文原版（使用纯净 app.asar.bak）
echo.
set "ACTION="
set /p "ACTION=请选择操作 [Enter=更新 / C=仅检查 / R=还原]: "

if /I "%ACTION%"=="C" (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Mode check
  goto DONE
)
if /I "%ACTION%"=="R" (
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Mode restore
  goto DONE
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Mode update

:DONE
echo.
pause
endlocal
