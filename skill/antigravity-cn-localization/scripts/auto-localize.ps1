<#
.SYNOPSIS
  Antigravity Chinese Localization Auto-Updater (Zero Node.js / Zero Git)
.DESCRIPTION
  Checks installed Antigravity version, fetches matching localization release from
  antigravity-cn-community/Antigravity-Chinese-Localization (with Web Atom fallback
  to bypass GitHub API rate limits), verifies ASAR version & SHA-256, preserves a
  clean app.asar.bak, and safely applies or restores localization.
#>
[CmdletBinding()]
param(
  [ValidateSet('check', 'update', 'detached-update', 'apply-cached', 'restore')]
  [string]$Mode = 'check',
  [string]$AntigravityDir = '',
  [string]$PatchFile = '',
  [switch]$Force,
  [switch]$NoStart,
  [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'
try {
  [Console]::InputEncoding = [System.Text.Encoding]::UTF8
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  $OutputEncoding = [System.Text.Encoding]::UTF8
} catch {}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$UpstreamRepo = 'antigravity-cn-community/Antigravity-Chinese-Localization'
$WebRoot = "https://github.com/$UpstreamRepo"
$UserAgent = 'Antigravity-CN-Auto-Updater/1.0'
$Marker = 'Antigravity 2.0 Chinese Localization Engine'
$MaxHeaderBytes = 4 * 1024 * 1024
$MaxPkgBytes = 1024 * 1024
$Latin1 = [System.Text.Encoding]::GetEncoding(28591)
$Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)

function Resolve-AntigravityPaths([string]$CustomDir) {
  $baseDir = if (-not [string]::IsNullOrWhiteSpace($CustomDir)) {
    $CustomDir.Trim()
  } else {
    Join-Path $env:LOCALAPPDATA 'Programs\antigravity'
  }
  $resDir = Join-Path $baseDir 'resources'
  if (-not (Test-Path -LiteralPath (Join-Path $resDir 'app.asar') -PathType Leaf)) {
    $altRes = Join-Path $baseDir 'Resources'
    if (Test-Path -LiteralPath (Join-Path $altRes 'app.asar') -PathType Leaf) {
      $resDir = $altRes
    }
  }
  return @{
    BaseDir      = $baseDir
    ResourcesDir = $resDir
    ExePath      = Join-Path $baseDir 'Antigravity.exe'
    AsarPath     = Join-Path $resDir 'app.asar'
    BakPath      = Join-Path $resDir 'app.asar.bak'
  }
}

function Normalize-Ver([string]$Ver) {
  if ([string]::IsNullOrWhiteSpace($Ver)) { return '' }
  $v = $Ver.Trim()
  if ($v.Length -gt 128 -or $v -match '[\x00-\x1f\x7f]') { return '' }
  return ($v -replace '^[vV]', '')
}

function Read-ExactBytes([System.IO.FileStream]$Stream, [int]$Count, [int64]$Offset) {
  if ($Offset -lt 0 -or $Count -lt 0 -or ($Offset + $Count) -gt $Stream.Length) {
    throw 'Truncated ASAR range'
  }
  [void]$Stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
  $buf = New-Object byte[] $Count
  $readTotal = 0
  while ($readTotal -lt $Count) {
    $n = $Stream.Read($buf, $readTotal, $Count - $readTotal)
    if ($n -le 0) { throw 'Truncated ASAR data' }
    $readTotal += $n
  }
  return $buf
}

function Has-ReparsePoint([string]$TargetPath) {
  if ([string]::IsNullOrWhiteSpace($TargetPath) -or -not (Test-Path -LiteralPath $TargetPath)) { return $false }
  $item = Get-Item -LiteralPath $TargetPath -Force
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
  if (-not $item.PSIsContainer) {
    $parentDir = [System.IO.Path]::GetDirectoryName($item.FullName)
    if (-not [string]::IsNullOrEmpty($parentDir) -and (Test-Path -LiteralPath $parentDir)) {
      $dirItem = Get-Item -LiteralPath $parentDir -Force
      if (($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
    }
  }
  return $false
}

function Read-AsarPackageVersion([string]$AsarPath) {
  if ([string]::IsNullOrWhiteSpace($AsarPath) -or -not (Test-Path -LiteralPath $AsarPath -PathType Leaf)) {
    return $null
  }
  $item = Get-Item -LiteralPath $AsarPath -Force
  if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $null }
  $fs = $null
  try {
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $fs = New-Object System.IO.FileStream($item.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $archiveSize = $fs.Length
    if ($archiveSize -lt 16) { return $null }

    $prefix = Read-ExactBytes -Stream $fs -Count 8 -Offset 0
    $sizePickle = [System.BitConverter]::ToUInt32($prefix, 0)
    $headerSize = [System.BitConverter]::ToUInt32($prefix, 4)
    if ($sizePickle -ne 4 -or $headerSize -lt 8 -or $headerSize -gt $MaxHeaderBytes -or ($headerSize % 4) -ne 0 -or $headerSize -gt ($archiveSize - 8)) {
      return $null
    }

    $header = Read-ExactBytes -Stream $fs -Count ([int]$headerSize) -Offset 8
    $payloadSize = [System.BitConverter]::ToUInt32($header, 0)
    $jsonSize = [System.BitConverter]::ToInt32($header, 4)
    $alignedSize = 8 + [int]([Math]::Ceiling($jsonSize / 4.0) * 4)
    if ($payloadSize -ne ($headerSize - 4) -or $jsonSize -le 0 -or $jsonSize -gt ($headerSize - 8) -or $alignedSize -ne $headerSize) {
      return $null
    }

    $headerJson = $Utf8Strict.GetString($header, 8, $jsonSize)
    $tree = $headerJson | ConvertFrom-Json
    if ($null -eq $tree -or $null -eq $tree.files) { return $null }
    $pkgProp = $tree.files.PSObject.Properties['package.json']
    if ($null -eq $pkgProp -or $null -eq $pkgProp.Value) { return $null }
    $entry = $pkgProp.Value
    if ($null -ne $entry.PSObject.Properties['link'] -or $null -ne $entry.PSObject.Properties['files']) { return $null }
    if ($null -eq $entry.size) { return $null }
    $pkgSize = [int64]$entry.size
    if ($pkgSize -lt 1 -or $pkgSize -gt $MaxPkgBytes) { return $null }

    $pkgBytes = $null
    if ($entry.unpacked -eq $true) {
      $unpackedDir = "$($item.FullName).unpacked"
      if (-not (Test-Path -LiteralPath $unpackedDir -PathType Container) -or (Has-ReparsePoint $unpackedDir)) { return $null }
      $unpackedPkg = Join-Path $unpackedDir 'package.json'
      if (-not (Test-Path -LiteralPath $unpackedPkg -PathType Leaf)) { return $null }
      $uItem = Get-Item -LiteralPath $unpackedPkg -Force
      if (($uItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or $uItem.Length -ne $pkgSize) { return $null }
      $ufs = New-Object System.IO.FileStream($uItem.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
      try {
        $pkgBytes = Read-ExactBytes -Stream $ufs -Count ([int]$pkgSize) -Offset 0
      } finally {
        $ufs.Dispose()
      }
    } else {
      if ($null -eq $entry.offset -or ($entry.offset -isnot [string]) -or ($entry.offset -notmatch '^\d+$')) { return $null }
      $offset = [int64]$entry.offset
      $pos = [int64]8 + [int64]$headerSize + $offset
      if ($offset -lt 0 -or $pos -lt (8 + $headerSize) -or $pkgSize -gt ($archiveSize - $pos)) { return $null }
      $pkgBytes = Read-ExactBytes -Stream $fs -Count ([int]$pkgSize) -Offset $pos
    }

    $pkgJson = $Utf8Strict.GetString($pkgBytes)
    $meta = $pkgJson | ConvertFrom-Json
    if ($null -eq $meta -or ($meta.version -isnot [string])) { return $null }
    $norm = Normalize-Ver $meta.version
    if ([string]::IsNullOrEmpty($norm)) { return $null }
    return $meta.version.Trim()
  } catch {
    return $null
  } finally {
    if ($null -ne $fs) { $fs.Dispose() }
  }
}

function Test-LocalizedAsar([string]$AsarPath) {
  if ([string]::IsNullOrWhiteSpace($AsarPath) -or -not (Test-Path -LiteralPath $AsarPath -PathType Leaf)) {
    return $false
  }
  $fs = $null
  try {
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $fs = New-Object System.IO.FileStream($AsarPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $chunkSize = 4 * 1024 * 1024
    $overlap = 128
    $buf = New-Object byte[] ($chunkSize + $overlap)
    $carry = 0
    while ($true) {
      $read = $fs.Read($buf, $carry, $chunkSize)
      if ($read -le 0) { break }
      $total = $carry + $read
      $text = $Latin1.GetString($buf, 0, $total)
      if ($text.IndexOf($Marker, [System.StringComparison]::Ordinal) -ge 0) {
        return $true
      }
      if ($total -gt $overlap) {
        [System.Array]::Copy($buf, $total - $overlap, $buf, 0, $overlap)
        $carry = $overlap
      } else {
        $carry = $total
      }
    }
    return $false
  } catch {
    return $false
  } finally {
    if ($null -ne $fs) { $fs.Dispose() }
  }
}

function Get-FileSha256Hex([string]$FilePath) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
  $fs = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
  try {
    $hash = $sha.ComputeHash($fs)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
  } finally {
    $fs.Dispose()
    $sha.Dispose()
  }
}

function Replace-FileSafely([string]$TempFile, [string]$DestFile) {
  if (Test-Path -LiteralPath $DestFile -PathType Leaf) {
    $lastErr = $null
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
      try {
        [System.IO.File]::Replace($TempFile, $DestFile, [System.Management.Automation.Language.NullString]::Value, $true)
        return
      } catch {
        $lastErr = $_
        if ($attempt -lt 4) { Start-Sleep -Milliseconds 300 }
      }
    }
    throw $lastErr
  } else {
    [System.IO.File]::Move($TempFile, $DestFile)
  }
}

function Fetch-UpstreamReleaseTags {
  $headers = @{ 'User-Agent' = $UserAgent }
  $atomUrl = "$WebRoot/releases.atom"
  $resp = Invoke-WebRequest -Uri $atomUrl -Headers $headers -UseBasicParsing -TimeoutSec 20
  $xml = [xml]$resp.Content
  $tags = New-Object System.Collections.Generic.List[object]
  foreach ($entry in $xml.feed.entry) {
    $href = ''
    if ($entry.link -is [System.Array]) {
      foreach ($l in $entry.link) {
        if ($l.href -like '*/releases/tag/*') { $href = $l.href; break }
      }
    } elseif ($null -ne $entry.link) {
      $href = $entry.link.href
    }
    if ($href -match '/releases/tag/([^/?#]+)$') {
      $tag = [System.Uri]::UnescapeDataString($Matches[1])
      $tags.Add([PSCustomObject]@{
        Tag     = $tag
        Norm    = Normalize-Ver $tag
        Title   = [string]$entry.title
        Updated = [string]$entry.updated
        Url     = "$WebRoot/releases/tag/$tag"
      })
    }
  }
  return $tags
}

function Fetch-ReleaseAsarAsset([string]$Tag) {
  $headers = @{ 'User-Agent' = $UserAgent }
  $url = "$WebRoot/releases/expanded_assets/$([System.Uri]::EscapeDataString($Tag))"
  $resp = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 20
  $html = $resp.Content
  $rows = $html -split '<li\b'
  $candidates = @()
  foreach ($row in $rows) {
    if ($row -match 'href="([^"]+/releases/download/[^"]+/(app\.asar\.ready|app\.asar))"') {
      $relPath = $Matches[1]
      $assetName = $Matches[2]
      $fullUrl = if ($relPath -like 'https://*') { $relPath } else { "https://github.com$relPath" }
      $sha = ''
      if ($row -match 'sha256:([a-fA-F0-9]{64})') {
        $sha = $Matches[1].ToLowerInvariant()
      }
      $candidates += [PSCustomObject]@{
        Name   = $assetName
        Url    = $fullUrl
        Sha256 = $sha
      }
    }
  }
  $picked = $candidates | Where-Object { $_.Name -eq 'app.asar.ready' } | Select-Object -First 1
  if ($null -eq $picked) {
    $picked = $candidates | Where-Object { $_.Name -eq 'app.asar' } | Select-Object -First 1
  }
  return $picked
}

function Find-MatchingRelease([string]$ClientNorm, $Releases) {
  # Exact match or hotfix suffix match (e.g., 2.38.0.1 for client 2.38.0), newest first (Atom feed is newest-first)
  $escaped = [regex]::Escape($ClientNorm)
  foreach ($r in $Releases) {
    if ($r.Norm -eq $ClientNorm -or $r.Norm -match "^$escaped\.\d+$") {
      return $r
    }
  }
  return $null
}

function Download-AndVerifyPatch($Release, $Asset, [string]$ClientNorm, [string]$CacheRoot) {
  $safeTag = ($Release.Tag -replace '[^A-Za-z0-9._-]', '_')
  $tagDir = Join-Path $CacheRoot $safeTag
  if (-not (Test-Path -LiteralPath $tagDir -PathType Container)) {
    New-Item -ItemType Directory -Path $tagDir -Force | Out-Null
  }
  $targetFile = Join-Path $tagDir 'app.asar.ready'
  $needDownload = $true

  if (Test-Path -LiteralPath $targetFile -PathType Leaf) {
    $cachedSha = Get-FileSha256Hex $targetFile
    $cachedVer = Normalize-Ver (Read-AsarPackageVersion $targetFile)
    $cachedLoc = Test-LocalizedAsar $targetFile
    if ($cachedLoc -and $cachedVer -eq $ClientNorm -and ([string]::IsNullOrEmpty($Asset.Sha256) -or $cachedSha -eq $Asset.Sha256)) {
      Write-Host "[缓存命中] 使用已校验的本地缓存: $targetFile"
      $needDownload = $false
    }
  }

  if ($needDownload) {
    $tmpFile = "$targetFile.download.$PID"
    Write-Host "[下载] 正在从 GitHub 下载 $($Release.Tag) / $($Asset.Name) ..."
    $headers = @{ 'User-Agent' = $UserAgent }
    try {
      Invoke-WebRequest -Uri $Asset.Url -Headers $headers -OutFile $tmpFile -UseBasicParsing -TimeoutSec 120
      $dlSha = Get-FileSha256Hex $tmpFile
      if (-not [string]::IsNullOrEmpty($Asset.Sha256) -and $dlSha -ne $Asset.Sha256) {
        throw "SHA-256 校验失败! 期望: $($Asset.Sha256), 实际: $dlSha"
      }
      $dlVer = Read-AsarPackageVersion $tmpFile
      $dlNorm = Normalize-Ver $dlVer
      if ($dlNorm -ne $ClientNorm) {
        throw "下载补丁内部版本 (v$dlVer) 与当前客户端版本 (v$ClientNorm) 不一致，已安全拦截!"
      }
      if (-not (Test-LocalizedAsar $tmpFile)) {
        throw "下载文件未检测到汉化指纹，已安全拦截!"
      }
      Replace-FileSafely -TempFile $tmpFile -DestFile $targetFile
      Write-Host "[校验通过] SHA-256 与 ASAR 内部版本 (v$dlVer) 均已核验。"
    } finally {
      if (Test-Path -LiteralPath $tmpFile -PathType Leaf) {
        try { [System.IO.File]::Delete($tmpFile) } catch {}
      }
    }
  }

  return @{
    Path   = $targetFile
    Sha256 = (Get-FileSha256Hex $targetFile)
  }
}

function Stop-AntigravityProcesses {
  Write-Host '[进程] 正在关闭 Antigravity 及语言服务进程...'
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    Get-Process -Name 'Antigravity', 'language_server' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    & cmd.exe /c "taskkill /F /IM Antigravity.exe /T >nul 2>&1" | Out-Null
    & cmd.exe /c "taskkill /F /IM language_server.exe /T >nul 2>&1" | Out-Null
  } finally {
    $ErrorActionPreference = $prevEap
  }
  for ($i = 0; $i -lt 30; $i++) {
    $alive = Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue
    if (-not $alive) { break }
    Start-Sleep -Milliseconds 500
  }
  Start-Sleep -Seconds 1
}

function Apply-VerifiedPatch($Paths, [string]$PatchPath, [string]$ClientNorm) {
  if ((Has-ReparsePoint $Paths.AsarPath) -or (Has-ReparsePoint $Paths.BakPath)) {
    throw '检测到符号链接/重解析点，出于安全原因中止替换。'
  }
  $targetDir = $Paths.ResourcesDir
  $token = "$PID.$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
  $bakTemp = Join-Path $targetDir "app.asar.temp.bak.$token"
  $stageTemp = Join-Path $targetDir "app.asar.temp.stage.$token"

  try {
    $curLocalized = Test-LocalizedAsar $Paths.AsarPath
    $bakExists = Test-Path -LiteralPath $Paths.BakPath -PathType Leaf
    $bakLocalized = $bakExists -and (Test-LocalizedAsar $Paths.BakPath)
    $bakVer = if ($bakExists) { Read-AsarPackageVersion $Paths.BakPath } else { $null }
    $bakNorm = Normalize-Ver $bakVer

    if (-not $curLocalized) {
      $needBak = (-not $bakExists) -or $bakLocalized -or ($bakNorm -ne $ClientNorm)
      if ($needBak) {
        if ($bakExists -and (-not $bakLocalized) -and (-not [string]::IsNullOrEmpty($bakNorm))) {
          $archiveBak = Join-Path $targetDir "app.asar.bak.$bakNorm.$(Get-Date -Format 'yyyyMMddHHmmss')"
          try { [System.IO.File]::Copy($Paths.BakPath, $archiveBak, $false) } catch {}
        }
        [System.IO.File]::Copy($Paths.AsarPath, $bakTemp, $true)
        if ((Get-FileSha256Hex $Paths.AsarPath) -ne (Get-FileSha256Hex $bakTemp)) {
          throw '备份 SHA-256 校验失败'
        }
        Replace-FileSafely -TempFile $bakTemp -DestFile $Paths.BakPath
        Write-Host "[备份] 已生成纯净英文原版备份: app.asar.bak (v$ClientNorm)"
      } else {
        Write-Host "[备份] 已有同版本纯净原版备份 app.asar.bak (v$bakVer)，无需重复覆盖。"
      }
    } else {
      Write-Host '[备份] 当前客户端已汉化，跳过原版备份刷新，保护现有 app.asar.bak。'
    }

    [System.IO.File]::Copy($PatchPath, $stageTemp, $true)
    if ((Get-FileSha256Hex $PatchPath) -ne (Get-FileSha256Hex $stageTemp)) {
      throw '临时补丁文件 SHA-256 校验失败'
    }
    if ((Normalize-Ver (Read-AsarPackageVersion $stageTemp)) -ne $ClientNorm) {
      throw '替换前二次版本校验失败'
    }
    Replace-FileSafely -TempFile $stageTemp -DestFile $Paths.AsarPath
    Write-Host "[完成] 已安全替换为汉化包 (v$ClientNorm)。"
  } finally {
    if (Test-Path -LiteralPath $bakTemp -PathType Leaf) { try { [System.IO.File]::Delete($bakTemp) } catch {} }
    if (Test-Path -LiteralPath $stageTemp -PathType Leaf) { try { [System.IO.File]::Delete($stageTemp) } catch {} }
  }
}

function Find-MatchingOfficialBackup([string]$TargetDir, [string]$TargetNorm) {
  $candidates = New-Object System.Collections.Generic.List[System.IO.FileInfo]
  $primaryBak = Join-Path $TargetDir 'app.asar.bak'
  if (Test-Path -LiteralPath $primaryBak -PathType Leaf) {
    $candidates.Add((Get-Item -LiteralPath $primaryBak -Force))
  }
  $extraBaks = @(
    Get-ChildItem -LiteralPath $TargetDir -Filter 'app.asar.backup-*' -File -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $TargetDir -Filter 'app.asar.bak.*' -File -ErrorAction SilentlyContinue
  ) | Sort-Object LastWriteTimeUtc -Descending
  foreach ($f in $extraBaks) {
    if ($f.Name -notlike '*.temp.*') { $candidates.Add($f) }
  }
  foreach ($cand in $candidates) {
    if (($cand.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
    if (Test-LocalizedAsar $cand.FullName) { continue }
    $cVer = Read-AsarPackageVersion $cand.FullName
    if ((Normalize-Ver $cVer) -eq $TargetNorm) {
      return $cand
    }
  }
  return $null
}

# --- Main ---
$paths = Resolve-AntigravityPaths $AntigravityDir
if (-not (Test-Path -LiteralPath $paths.AsarPath -PathType Leaf)) {
  Write-Host "[错误] 未找到 Antigravity 客户端文件: $($paths.AsarPath)"
  exit 1
}

$clientVer = Read-AsarPackageVersion $paths.AsarPath
$clientNorm = Normalize-Ver $clientVer
if ([string]::IsNullOrEmpty($clientNorm)) {
  Write-Host "[错误] 无法解析当前客户端 app.asar 内部版本号，已中止。"
  exit 22
}
$isLocalized = Test-LocalizedAsar $paths.AsarPath
$curSha = Get-FileSha256Hex $paths.AsarPath

$bakVer = if (Test-Path -LiteralPath $paths.BakPath -PathType Leaf) { Read-AsarPackageVersion $paths.BakPath } else { $null }
$bakLoc = if ($bakVer) { Test-LocalizedAsar $paths.BakPath } else { $false }

Write-Host "======================================================="
Write-Host "  Antigravity 汉化状态与自动更新工具 (免 Node.js 版)"
Write-Host "======================================================="
Write-Host "安装目录   : $($paths.BaseDir)"
Write-Host "客户端版本 : v$clientVer"
Write-Host "当前状态   : $(if ($isLocalized) { '已汉化' } else { '官方英文原版' })"
Write-Host "原版备份   : $(if ($bakVer) { "app.asar.bak (v$bakVer, $(if ($bakLoc) { '已被汉化污染' } else { '纯净原版' }))" } else { '无' })"

if ($Mode -eq 'restore') {
  if (-not $isLocalized) {
    Write-Host "[提示] 当前已是官方英文原版，无需还原。"
    exit 0
  }
  $bak = Find-MatchingOfficialBackup -TargetDir $paths.ResourcesDir -TargetNorm $clientNorm
  if ($null -eq $bak) {
    Write-Host "[错误] 未找到与当前版本 (v$clientVer) 匹配的纯净英文原版备份，无法还原。"
    exit 31
  }
  Write-Host "[还原] 已匹配纯净原版备份: $($bak.Name) (v$clientVer)"
  if (-not $NoPrompt) {
    Write-Host '按回车键关闭 Antigravity 并还原官方英文原版，或按 Ctrl+C 取消...'
    [void](Read-Host)
  }
  Stop-AntigravityProcesses
  $token = "$PID.$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
  $restoreTemp = Join-Path $paths.ResourcesDir "app.asar.temp.restore.$token"
  try {
    [System.IO.File]::Copy($bak.FullName, $restoreTemp, $true)
    if ((Get-FileSha256Hex $bak.FullName) -ne (Get-FileSha256Hex $restoreTemp)) {
      throw '还原文件 SHA-256 校验失败'
    }
    Replace-FileSafely -TempFile $restoreTemp -DestFile $paths.AsarPath
    Write-Host "[成功] 已还原为官方英文原版 (v$clientVer)！"
  } finally {
    if (Test-Path -LiteralPath $restoreTemp -PathType Leaf) { try { [System.IO.File]::Delete($restoreTemp) } catch {} }
  }
  if (-not $NoStart -and (Test-Path -LiteralPath $paths.ExePath -PathType Leaf)) {
    Start-Process -FilePath $paths.ExePath
  }
  exit 0
}

if ($Mode -eq 'apply-cached') {
  if ([string]::IsNullOrWhiteSpace($PatchFile) -or -not (Test-Path -LiteralPath $PatchFile -PathType Leaf)) {
    Write-Host "[错误] 未找到预下载补丁文件: $PatchFile"
    exit 1
  }
  $patchVer = Read-AsarPackageVersion $PatchFile
  $patchNorm = Normalize-Ver $patchVer
  if ($patchNorm -ne $clientNorm) {
    Write-Host "[安全拦截] 缓存补丁版本 (v$patchVer) 与客户端版本 (v$clientVer) 不一致！"
    exit 20
  }
  if (-not (Test-LocalizedAsar $PatchFile)) {
    Write-Host '[安全拦截] 缓存补丁缺少汉化指纹！'
    exit 21
  }
  try {
    Stop-AntigravityProcesses
    Apply-VerifiedPatch -Paths $paths -PatchPath $PatchFile -ClientNorm $clientNorm
  } finally {
    if (-not $NoStart -and (Test-Path -LiteralPath $paths.ExePath -PathType Leaf)) {
      Write-Host '[启动] 正在重新启动 Antigravity...'
      Start-Process -FilePath $paths.ExePath
    }
  }
  exit 0
}

Write-Host ""
Write-Host "[联网] 正在查询上游仓库 Releases ($UpstreamRepo)..."
$releases = Fetch-UpstreamReleaseTags
$latestRel = $releases | Select-Object -First 1
if ($null -ne $latestRel) {
  Write-Host "社区最新   : $($latestRel.Tag) (更新于 $($latestRel.Updated))"
}

$matchedRel = Find-MatchingRelease -ClientNorm $clientNorm -Releases $releases
if ($null -eq $matchedRel) {
  Write-Host ""
  Write-Host "[安全拦截] 尚未找到与本机客户端 v$clientVer 完全匹配的社区汉化 Release！"
  Write-Host "           为防止跨版本覆盖导致白屏，本次已安全停止。"
  if ($null -ne $latestRel) {
    Write-Host "           当前社区最新版为 $($latestRel.Tag)，请等客户端与社区版本对齐后再运行。"
  }
  exit 20
}

Write-Host "匹配版本   : $($matchedRel.Tag) ($($matchedRel.Url))"
$asset = Fetch-ReleaseAsarAsset -Tag $matchedRel.Tag
if ($null -eq $asset) {
  Write-Host "[错误] Release $($matchedRel.Tag) 中未找到 app.asar.ready 或 app.asar 资产。"
  exit 21
}

$alreadyLatest = $isLocalized -and (-not [string]::IsNullOrEmpty($asset.Sha256)) -and ($curSha -eq $asset.Sha256)
if ($Mode -eq 'check') {
  Write-Host ""
  if ($alreadyLatest) {
    Write-Host "[状态正常] 本机已是匹配当前客户端 v$clientVer 的最新汉化包 ($($matchedRel.Tag))。"
    exit 0
  } elseif ($isLocalized) {
    Write-Host "[可更新] 检测到同版本更新的汉化补丁 ($($matchedRel.Tag))，可执行 update 模式升级。"
    exit 10
  } else {
    Write-Host "[可安装] 已找到完全匹配的汉化补丁 ($($matchedRel.Tag))，可执行 update 模式安装。"
    exit 10
  }
}

if ($alreadyLatest -and (-not $Force)) {
  Write-Host ""
  Write-Host "[状态正常] 当前已安装最新匹配汉化 ($($matchedRel.Tag))，SHA-256 完全一致，无需重复覆盖。"
  exit 0
}

$cacheRoot = Join-Path $env:LOCALAPPDATA 'AntigravityCnUpdater\downloads'
$patch = Download-AndVerifyPatch -Release $matchedRel -Asset $asset -ClientNorm $clientNorm -CacheRoot $cacheRoot

if ($isLocalized -and ($curSha -eq $patch.Sha256) -and (-not $Force)) {
  Write-Host "[状态正常] 当前客户端与下载的补丁 SHA-256 完全一致，无需重复覆盖。"
  exit 0
}

if ($Mode -eq 'detached-update') {
  # Used when invoked from inside Antigravity itself:
  # Schedules an interactive Windows task (/IT) that waits 2s, closes Antigravity,
  # applies the already-downloaded & verified patch offline, restarts Antigravity,
  # writes a log, and cleans up itself.
  $taskName = "AntigravityCnUpdate_$(Get-Date -Format 'yyyyMMddHHmmss')"
  $runnerDir = Join-Path $env:LOCALAPPDATA 'AntigravityCnUpdater\run'
  if (-not (Test-Path -LiteralPath $runnerDir -PathType Container)) {
    New-Item -ItemType Directory -Path $runnerDir -Force | Out-Null
  }
  $runnerPs1 = Join-Path $runnerDir "$taskName.ps1"
  $logFile = Join-Path $env:LOCALAPPDATA 'AntigravityCnUpdater\last-update.log'
  $selfScript = $PSCommandPath
  $runnerCode = @"
Start-Sleep -Seconds 2
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$($selfScript -replace "'","''")' -Mode apply-cached -AntigravityDir '$($paths.BaseDir -replace "'","''")' -PatchFile '$($patch.Path -replace "'","''")' $(if ($NoStart) { '-NoStart' } else { '' }) *>&1 | Out-File -FilePath '$($logFile -replace "'","''")' -Encoding utf8
& schtasks.exe /Delete /TN '$taskName' /F 2>`$null | Out-Null
Remove-Item -LiteralPath '$($runnerPs1 -replace "'","''")' -Force -ErrorAction SilentlyContinue
"@
  [IO.File]::WriteAllText($runnerPs1, $runnerCode, (New-Object System.Text.UTF8Encoding($false)))
  $tr = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$runnerPs1`""
  Write-Host "[后台切换] 补丁已预下载并校验通过，正在通过任务计划程序创建交互式更新任务 ($taskName)..."
  & schtasks.exe /Create /TN $taskName /TR $tr /SC ONCE /ST 23:59 /IT /F | Out-Null
  if ($LASTEXITCODE -ne 0) {
    throw "创建任务计划失败 (退出码 $LASTEXITCODE)"
  }
  & schtasks.exe /Run /TN $taskName | Out-Null
  if ($LASTEXITCODE -ne 0) {
    & schtasks.exe /Delete /TN $taskName /F 2>$null | Out-Null
    throw "触发任务计划失败 (退出码 $LASTEXITCODE)"
  }
  Write-Host "[已启动] Antigravity 将在 2 秒后自动重启并应用 $($matchedRel.Tag) 汉化补丁（日志：$logFile）！"
  exit 0
}

# Interactive / direct update mode
if (-not $NoPrompt) {
  Write-Host ""
  Write-Host "准备安装 $($matchedRel.Tag) 汉化补丁（需要关闭当前 Antigravity，请先保存未保存的工作）。"
  Write-Host "按回车键继续，或按 Ctrl+C 取消..."
  [void](Read-Host)
}

Stop-AntigravityProcesses
Apply-VerifiedPatch -Paths $paths -PatchPath $patch.Path -ClientNorm $clientNorm

if (-not $NoStart -and (Test-Path -LiteralPath $paths.ExePath -PathType Leaf)) {
  Write-Host "[启动] 正在重新启动 Antigravity..."
  Start-Process -FilePath $paths.ExePath
}
exit 0
