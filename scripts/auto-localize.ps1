<#
.SYNOPSIS
  Antigravity Chinese Localization Dual-Engine Auto-Updater (Zero Node.js / Zero Git)
.DESCRIPTION
  Dual-engine Windows localization updater for Antigravity:
    Engine 1 (Official Prebuilt Release):
      Checks installed Antigravity version and downloads the exact matching prebuilt
      app.asar.ready from antigravity-cn-community/Antigravity-Chinese-Localization
      (via GitHub Atom + expanded_assets, immune to anonymous API rate limits).
    Engine 2 (Zero-Node.js Local Dynamic Injection Fallback):
      When the official client is newer than the latest community Release (e.g. v2.41.0
      vs v2.40.0), extracts the verified DOM translation engine & dictionary from the
      latest upstream app.asar.ready and dynamically injects it into YOUR OWN local
      client's dist/preload.js (repacking a clean ASAR with updated offsets & SHA-256
      integrity blocks), without downgrading the client or requiring Node.js/Python.
#>
[CmdletBinding()]
param(
  [ValidateSet('check', 'update', 'detached-update', 'apply-cached', 'restore')]
  [string]$Mode = 'check',
  [string]$AntigravityDir = '',
  [string]$PatchFile = '',
  [switch]$NoDynamicFallback,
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
$UserAgent = 'Antigravity-CN-Auto-Updater/2.0'
$Marker = 'Antigravity 2.0 Chinese Localization Engine'
$MarkerStart = '// Antigravity 2.0 Chinese Localization Engine'
$MarkerEnd = '// Antigravity 2.0 Chinese Localization Engine End'
$DynamicTagPrefix = '// Antigravity-CN-Dynamic-Bridge-Source: '
$MaxHeaderBytes = 8 * 1024 * 1024
$MaxPkgBytes = 1024 * 1024
$AsarBlockSize = 4 * 1024 * 1024
$Latin1 = [System.Text.Encoding]::GetEncoding(28591)
$Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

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

function Read-AsarHeader([string]$AsarPath) {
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
    return @{
      HeaderSize  = [int64]$headerSize
      DataOffset  = [int64]8 + [int64]$headerSize
      ArchiveSize = $archiveSize
      Tree        = $tree
    }
  } catch {
    return $null
  } finally {
    if ($null -ne $fs) { $fs.Dispose() }
  }
}

function Read-AsarEntryBytes([string]$AsarPath, [string[]]$PathSegments) {
  $hdr = Read-AsarHeader $AsarPath
  if ($null -eq $hdr) { return $null }
  $node = $hdr.Tree
  for ($i = 0; $i -lt $PathSegments.Length; $i++) {
    $seg = $PathSegments[$i]
    if ($null -eq $node.PSObject.Properties['files']) { return $null }
    $prop = $node.files.PSObject.Properties[$seg]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $null }
    $node = $prop.Value
  }
  if ($null -ne $node.PSObject.Properties['link'] -or $null -ne $node.PSObject.Properties['files']) { return $null }
  if ($null -eq $node.size) { return $null }
  $size = [int64]$node.size
  if ($size -lt 0) { return $null }
  if ($size -eq 0) { return (New-Object byte[] 0) }

  $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
  if ($node.unpacked -eq $true) {
    $rel = [System.IO.Path]::Combine($PathSegments)
    $unpackedFile = Join-Path "$AsarPath.unpacked" $rel
    if (-not (Test-Path -LiteralPath $unpackedFile -PathType Leaf)) { return $null }
    $ufs = New-Object System.IO.FileStream($unpackedFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try { return (Read-ExactBytes -Stream $ufs -Count ([int]$size) -Offset 0) } finally { $ufs.Dispose() }
  } else {
    if ($null -eq $node.offset -or ($node.offset -isnot [string]) -or ($node.offset -notmatch '^\d+$')) { return $null }
    $pos = $hdr.DataOffset + [int64]$node.offset
    $fs = New-Object System.IO.FileStream($AsarPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try { return (Read-ExactBytes -Stream $fs -Count ([int]$size) -Offset $pos) } finally { $fs.Dispose() }
  }
}

function Read-AsarPackageVersion([string]$AsarPath) {
  try {
    $pkgBytes = Read-AsarEntryBytes -AsarPath $AsarPath -PathSegments @('package.json')
    if ($null -eq $pkgBytes -or $pkgBytes.Length -lt 1 -or $pkgBytes.Length -gt $MaxPkgBytes) { return $null }
    $meta = ($Utf8Strict.GetString($pkgBytes)) | ConvertFrom-Json
    if ($null -eq $meta -or ($meta.version -isnot [string])) { return $null }
    $norm = Normalize-Ver $meta.version
    if ([string]::IsNullOrEmpty($norm)) { return $null }
    return $meta.version.Trim()
  } catch {
    return $null
  }
}

function Get-AsarDynamicBridgeSource([string]$AsarPath) {
  try {
    $preloadBytes = Read-AsarEntryBytes -AsarPath $AsarPath -PathSegments @('dist', 'preload.js')
    if ($null -eq $preloadBytes -or $preloadBytes.Length -eq 0) { return $null }
    $text = $Utf8NoBom.GetString($preloadBytes)
    $idx = $text.IndexOf($DynamicTagPrefix, [System.StringComparison]::Ordinal)
    if ($idx -lt 0) { return $null }
    $start = $idx + $DynamicTagPrefix.Length
    $end = $text.IndexOf("`n", $start)
    if ($end -lt 0) { $end = $text.Length }
    return $text.Substring($start, $end - $start).Trim()
  } catch {
    return $null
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

function Get-BytesSha256Hex([byte[]]$Bytes) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $hash = $sha.ComputeHash($Bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
  } finally {
    $sha.Dispose()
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

function New-AsarIntegrity([byte[]]$Bytes) {
  $fullHash = Get-BytesSha256Hex $Bytes
  $blocks = New-Object System.Collections.Generic.List[string]
  if ($Bytes.Length -eq 0) {
    $blocks.Add($fullHash)
  } else {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      $off = 0
      while ($off -lt $Bytes.Length) {
        $len = [Math]::Min($AsarBlockSize, $Bytes.Length - $off)
        $h = $sha.ComputeHash($Bytes, $off, $len)
        $blocks.Add(([System.BitConverter]::ToString($h) -replace '-', '').ToLowerInvariant())
        $off += $len
      }
    } finally {
      $sha.Dispose()
    }
  }
  return [ordered]@{
    algorithm = 'SHA256'
    hash      = $fullHash
    blockSize = $AsarBlockSize
    blocks    = @($blocks.ToArray())
  }
}

function Extract-InjectionBlockFromAsar([string]$SourceAsarPath) {
  $bytes = Read-AsarEntryBytes -AsarPath $SourceAsarPath -PathSegments @('dist', 'preload.js')
  if ($null -eq $bytes -or $bytes.Length -eq 0) {
    throw '无法从上游补丁包中读取 dist/preload.js'
  }
  $text = $Utf8NoBom.GetString($bytes)
  $startIdx = $text.IndexOf($MarkerStart, [System.StringComparison]::Ordinal)
  if ($startIdx -lt 0) {
    throw '上游补丁包 dist/preload.js 中未找到汉化引擎起始标记'
  }
  $endIdx = $text.IndexOf($MarkerEnd, $startIdx, [System.StringComparison]::Ordinal)
  if ($endIdx -lt 0) {
    return $text.Substring($startIdx).Trim()
  }
  return $text.Substring($startIdx, ($endIdx + $MarkerEnd.Length) - $startIdx).Trim()
}

function Build-DynamicPatchedAsar([string]$BaseAsarPath, [string]$InjectionBlock, [string]$SourceTag, [string]$OutAsarPath) {
  $hdr = Read-AsarHeader $BaseAsarPath
  if ($null -eq $hdr) { throw "无法解析原版 ASAR 头: $BaseAsarPath" }

  # Prepare replacement map for renderer preload scripts
  $taggedBlock = "`n`n$DynamicTagPrefix$SourceTag`n$InjectionBlock`n"
  $replacements = @{}
  foreach ($relTarget in @('dist/preload.js', 'dist/wizardPreload.js')) {
    $segs = $relTarget.Split('/')
    $origBytes = Read-AsarEntryBytes -AsarPath $BaseAsarPath -PathSegments $segs
    if ($null -ne $origBytes) {
      $origText = $Utf8NoBom.GetString($origBytes)
      if ($origText.IndexOf($Marker, [System.StringComparison]::Ordinal) -ge 0) {
        throw "基准文件 $relTarget 已包含汉化指纹，拒绝二次注入"
      }
      $newBytes = $Utf8NoBom.GetBytes($origText + $taggedBlock)
      $replacements[$relTarget] = $newBytes
    }
  }
  if ($replacements.Count -eq 0) {
    throw '本机 app.asar 中未找到可注入的 dist/preload.js'
  }

  # Walk ASAR tree, rebuild packed file plan and update offsets/sizes/integrity
  $copyPlan = New-Object System.Collections.Generic.List[object]
  $script:nextOffset = [int64]0

  function Convert-TreeNode($Node, [string]$Prefix) {
    if ($null -ne $Node.PSObject.Properties['files']) {
      $filesMap = [ordered]@{}
      foreach ($prop in $Node.files.PSObject.Properties) {
        $childPath = if ([string]::IsNullOrEmpty($Prefix)) { $prop.Name } else { "$Prefix/$($prop.Name)" }
        $filesMap[$prop.Name] = Convert-TreeNode -Node $prop.Value -Prefix $childPath
      }
      return [ordered]@{ files = $filesMap }
    }

    $entry = [ordered]@{}
    if ($null -ne $Node.PSObject.Properties['link']) {
      $entry['link'] = $Node.link
      return $entry
    }
    if ($Node.unpacked -eq $true) {
      $entry['size'] = [int64]$Node.size
      $entry['unpacked'] = $true
      if ($Node.executable -eq $true) { $entry['executable'] = $true }
      if ($null -ne $Node.PSObject.Properties['integrity']) { $entry['integrity'] = $Node.integrity }
      return $entry
    }

    if ($replacements.ContainsKey($Prefix)) {
      $newBytes = $replacements[$Prefix]
      $entry['size'] = [int64]$newBytes.Length
      $entry['offset'] = [string]$script:nextOffset
      if ($Node.executable -eq $true) { $entry['executable'] = $true }
      if ($null -ne $Node.PSObject.Properties['integrity']) {
        $entry['integrity'] = New-AsarIntegrity $newBytes
      }
      $copyPlan.Add([PSCustomObject]@{ Kind = 'bytes'; Bytes = $newBytes })
      $script:nextOffset += [int64]$newBytes.Length
      return $entry
    }

    $origSize = [int64]$Node.size
    $origOffset = [int64]$Node.offset
    $entry['size'] = $origSize
    $entry['offset'] = [string]$script:nextOffset
    if ($Node.executable -eq $true) { $entry['executable'] = $true }
    if ($null -ne $Node.PSObject.Properties['integrity']) { $entry['integrity'] = $Node.integrity }
    if ($origSize -gt 0) {
      $copyPlan.Add([PSCustomObject]@{ Kind = 'slice'; SrcOffset = ($hdr.DataOffset + $origOffset); Length = $origSize })
    }
    $script:nextOffset += $origSize
    return $entry
  }

  $newTree = Convert-TreeNode -Node $hdr.Tree -Prefix ''
  $jsonStr = $newTree | ConvertTo-Json -Depth 100 -Compress
  $jsonBytes = $Utf8NoBom.GetBytes($jsonStr)
  $padLen = (4 - ($jsonBytes.Length % 4)) % 4
  $headerSize = [uint32](8 + $jsonBytes.Length + $padLen)
  $payloadSize = [uint32]($headerSize - 4)

  $tmpOut = "$OutAsarPath.build.$PID"
  $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
  $inFs = $null
  $outFs = $null
  try {
    $inFs = New-Object System.IO.FileStream($BaseAsarPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $outFs = New-Object System.IO.FileStream($tmpOut, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)

    $outFs.Write([BitConverter]::GetBytes([uint32]4), 0, 4)
    $outFs.Write([BitConverter]::GetBytes($headerSize), 0, 4)
    $outFs.Write([BitConverter]::GetBytes($payloadSize), 0, 4)
    $outFs.Write([BitConverter]::GetBytes([uint32]$jsonBytes.Length), 0, 4)
    $outFs.Write($jsonBytes, 0, $jsonBytes.Length)
    if ($padLen -gt 0) {
      $padBytes = New-Object byte[] $padLen
      $outFs.Write($padBytes, 0, $padLen)
    }

    $copyBuf = New-Object byte[] (1024 * 1024)
    foreach ($item in $copyPlan) {
      if ($item.Kind -eq 'bytes') {
        $outFs.Write($item.Bytes, 0, $item.Bytes.Length)
      } else {
        [void]$inFs.Seek($item.SrcOffset, [System.IO.SeekOrigin]::Begin)
        $rem = [int64]$item.Length
        while ($rem -gt 0) {
          $toRead = [int][Math]::Min($copyBuf.Length, $rem)
          $n = $inFs.Read($copyBuf, 0, $toRead)
          if ($n -le 0) { throw '复制原版 ASAR 数据块时提前到达文件尾' }
          $outFs.Write($copyBuf, 0, $n)
          $rem -= $n
        }
      }
    }
    $outFs.Flush()
    $outFs.Dispose(); $outFs = $null
    $inFs.Dispose(); $inFs = $null

    # Self-verify repacked ASAR
    $builtVer = Read-AsarPackageVersion $tmpOut
    $baseVer = Read-AsarPackageVersion $BaseAsarPath
    if ((Normalize-Ver $builtVer) -ne (Normalize-Ver $baseVer)) {
      throw "动态打包校验失败: 打包后版本 ($builtVer) 与原版 ($baseVer) 不一致"
    }
    if (-not (Test-LocalizedAsar $tmpOut)) {
      throw '动态打包校验失败: 未检测到汉化引擎指纹'
    }
    Replace-FileSafely -TempFile $tmpOut -DestFile $OutAsarPath
  } finally {
    if ($null -ne $outFs) { $outFs.Dispose() }
    if ($null -ne $inFs) { $inFs.Dispose() }
    if (Test-Path -LiteralPath $tmpOut -PathType Leaf) { try { [System.IO.File]::Delete($tmpOut) } catch {} }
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
  $escaped = [regex]::Escape($ClientNorm)
  foreach ($r in $Releases) {
    if ($r.Norm -eq $ClientNorm -or $r.Norm -match "^$escaped\.\d+$") {
      return $r
    }
  }
  return $null
}

function Download-ReleaseAsar($Release, $Asset, [string]$ExpectedNorm, [string]$CacheRoot) {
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
    $verOk = [string]::IsNullOrEmpty($ExpectedNorm) -or ($cachedVer -eq $ExpectedNorm)
    if ($cachedLoc -and $verOk -and ([string]::IsNullOrEmpty($Asset.Sha256) -or $cachedSha -eq $Asset.Sha256)) {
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
      if (-not [string]::IsNullOrEmpty($ExpectedNorm) -and $dlNorm -ne $ExpectedNorm) {
        throw "下载补丁内部版本 (v$dlVer) 与当前客户端版本 (v$ExpectedNorm) 不一致，已安全拦截!"
      }
      if (-not (Test-LocalizedAsar $tmpFile)) {
        throw '下载文件未检测到汉化指纹，已安全拦截!'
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
  Write-Host '[错误] 无法解析当前客户端 app.asar 内部版本号，已中止。'
  exit 22
}
$isLocalized = Test-LocalizedAsar $paths.AsarPath
$dynamicBridgeSrc = if ($isLocalized) { Get-AsarDynamicBridgeSource $paths.AsarPath } else { $null }
$curSha = Get-FileSha256Hex $paths.AsarPath

$bakVer = if (Test-Path -LiteralPath $paths.BakPath -PathType Leaf) { Read-AsarPackageVersion $paths.BakPath } else { $null }
$bakLoc = if ($bakVer) { Test-LocalizedAsar $paths.BakPath } else { $false }

$statusLabel = if (-not $isLocalized) {
  '官方英文原版'
} elseif (-not [string]::IsNullOrEmpty($dynamicBridgeSrc)) {
  "已汉化（本地动态注入版，词库来源 $dynamicBridgeSrc）"
} else {
  '已汉化（正式预制版）'
}

Write-Host '======================================================='
Write-Host '  Antigravity 双引擎自动汉化更新工具 (免 Node.js 版)'
Write-Host '======================================================='
Write-Host "安装目录   : $($paths.BaseDir)"
Write-Host "客户端版本 : v$clientVer"
Write-Host "当前状态   : $statusLabel"
Write-Host "原版备份   : $(if ($bakVer) { "app.asar.bak (v$bakVer, $(if ($bakLoc) { '已被汉化污染' } else { '纯净原版' }))" } else { '无' })"

if ($Mode -eq 'restore') {
  if (-not $isLocalized) {
    Write-Host '[提示] 当前已是官方英文原版，无需还原。'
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
    Write-Host "[错误] 未找到预构建补丁文件: $PatchFile"
    exit 1
  }
  $patchVer = Read-AsarPackageVersion $PatchFile
  $patchNorm = Normalize-Ver $patchVer
  if ($patchNorm -ne $clientNorm) {
    Write-Host "[安全拦截] 补丁版本 (v$patchVer) 与客户端版本 (v$clientVer) 不一致！"
    exit 20
  }
  if (-not (Test-LocalizedAsar $PatchFile)) {
    Write-Host '[安全拦截] 补丁文件缺少汉化指纹！'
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

Write-Host ''
Write-Host "[联网] 正在查询上游仓库 Releases ($UpstreamRepo)..."
$releases = Fetch-UpstreamReleaseTags
$latestRel = $releases | Select-Object -First 1
if ($null -eq $latestRel) {
  Write-Host '[错误] 无法获取上游 Releases 列表，请检查网络连接。'
  exit 21
}
Write-Host "社区最新   : $($latestRel.Tag) (更新于 $($latestRel.Updated))"

$matchedRel = Find-MatchingRelease -ClientNorm $clientNorm -Releases $releases
$useDynamic = $false
$targetRel = $null

if ($null -ne $matchedRel) {
  Write-Host "匹配策略   : 引擎 1（正式预制包） -> $($matchedRel.Tag)"
  $targetRel = $matchedRel
} elseif ($NoDynamicFallback) {
  Write-Host ''
  Write-Host "[安全拦截] 尚未找到与本机客户端 v$clientVer 完全匹配的社区汉化 Release（已禁用动态注入兜底）。"
  exit 20
} else {
  Write-Host "匹配策略   : 引擎 2（本地动态注入兜底） -> 从 $($latestRel.Tag) 提取最新词典与翻译引擎，嫁接到本机 v$clientVer 原版 app.asar"
  $useDynamic = $true
  $targetRel = $latestRel
}

$asset = Fetch-ReleaseAsarAsset -Tag $targetRel.Tag
if ($null -eq $asset) {
  Write-Host "[错误] Release $($targetRel.Tag) 中未找到 app.asar.ready 或 app.asar 资产。"
  exit 21
}

$alreadyOfficialLatest = (-not $useDynamic) -and $isLocalized -and [string]::IsNullOrEmpty($dynamicBridgeSrc) -and (-not [string]::IsNullOrEmpty($asset.Sha256)) -and ($curSha -eq $asset.Sha256)
$alreadyDynamicLatest = $useDynamic -and $isLocalized -and ($dynamicBridgeSrc -eq $targetRel.Tag)

if ($Mode -eq 'check') {
  Write-Host ''
  if ($alreadyOfficialLatest) {
    Write-Host "[状态正常] 本机已是匹配当前客户端 v$clientVer 的最新正式汉化包 ($($targetRel.Tag))。"
    exit 0
  } elseif ($alreadyDynamicLatest) {
    Write-Host "[状态正常] 本机 v$clientVer 已完成本地动态注入汉化（词库来源 $($targetRel.Tag)）；等社区发布 v$clientVer 正式包后可一键升级为满血版。"
    exit 0
  } elseif (-not $useDynamic) {
    $hint = if (-not [string]::IsNullOrEmpty($dynamicBridgeSrc)) { "可从动态注入版升级为正式满血版 ($($targetRel.Tag))" } else { "存在匹配的正式汉化包 ($($targetRel.Tag))" }
    Write-Host "[可更新] $hint，可执行 update / detached-update 模式安装。"
    exit 10
  } else {
    Write-Host "[可动态汉化] 社区尚未发布 v$clientVer 正式包，但可使用 $($targetRel.Tag) 词库对本机 v$clientVer 原版执行无损动态注入汉化。"
    exit 11
  }
}

if (($alreadyOfficialLatest -or $alreadyDynamicLatest) -and (-not $Force)) {
  Write-Host ''
  Write-Host "[状态正常] 当前已是可用最新汉化状态，无需重复覆盖。"
  exit 0
}

$cacheRoot = Join-Path $env:LOCALAPPDATA 'AntigravityCnUpdater\downloads'
$patchPathToApply = ''
$applyLabel = ''

if (-not $useDynamic) {
  $dl = Download-ReleaseAsar -Release $targetRel -Asset $asset -ExpectedNorm $clientNorm -CacheRoot $cacheRoot
  if ($isLocalized -and [string]::IsNullOrEmpty($dynamicBridgeSrc) -and ($curSha -eq $dl.Sha256) -and (-not $Force)) {
    Write-Host '[状态正常] 当前客户端与下载的正式补丁 SHA-256 完全一致，无需重复覆盖。'
    exit 0
  }
  $patchPathToApply = $dl.Path
  $applyLabel = "$($targetRel.Tag) 正式汉化包"
} else {
  # Engine 2: Local dynamic injection into clean local app.asar (no downgrade, no white screen)
  $baseOfficialAsar = if (-not $isLocalized) {
    $paths.AsarPath
  } else {
    $cleanBak = Find-MatchingOfficialBackup -TargetDir $paths.ResourcesDir -TargetNorm $clientNorm
    if ($null -eq $cleanBak) {
      throw "当前客户端已汉化且未找到同版本 (v$clientVer) 的纯净原版备份 app.asar.bak，无法安全执行二次动态注入。"
    }
    $cleanBak.FullName
  }

  $srcDl = Download-ReleaseAsar -Release $targetRel -Asset $asset -ExpectedNorm '' -CacheRoot $cacheRoot
  Write-Host "[动态提取] 正在从 $($targetRel.Tag) 补丁包提取最新翻译引擎与词库..."
  $injectionBlock = Extract-InjectionBlockFromAsar -SourceAsarPath $srcDl.Path
  Write-Host "[动态打包] 正在将翻译引擎无损注入本机 v$clientVer 原版 app.asar（不降级程序本体）..."
  $dynDir = Join-Path $env:LOCALAPPDATA "AntigravityCnUpdater\dynamic\v$clientNorm-from-$($targetRel.Tag -replace '[^A-Za-z0-9._-]','_')"
  if (-not (Test-Path -LiteralPath $dynDir -PathType Container)) {
    New-Item -ItemType Directory -Path $dynDir -Force | Out-Null
  }
  $dynOut = Join-Path $dynDir 'app.asar.dynamic'
  Build-DynamicPatchedAsar -BaseAsarPath $baseOfficialAsar -InjectionBlock $injectionBlock -SourceTag $targetRel.Tag -OutAsarPath $dynOut
  Write-Host "[校验通过] 已生成专属于 v$clientVer 的动态汉化包: $dynOut"
  $patchPathToApply = $dynOut
  $applyLabel = "v$clientVer 动态汉化包（词库来源 $($targetRel.Tag)）"
}

if ($Mode -eq 'detached-update') {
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
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$($selfScript -replace "'","''")' -Mode apply-cached -AntigravityDir '$($paths.BaseDir -replace "'","''")' -PatchFile '$($patchPathToApply -replace "'","''")' $(if ($NoStart) { '-NoStart' } else { '' }) *>&1 | Out-File -FilePath '$($logFile -replace "'","''")' -Encoding utf8
& schtasks.exe /Delete /TN '$taskName' /F 2>`$null | Out-Null
Remove-Item -LiteralPath '$($runnerPs1 -replace "'","''")' -Force -ErrorAction SilentlyContinue
"@
  [IO.File]::WriteAllText($runnerPs1, $runnerCode, $Utf8NoBom)
  $tr = "powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$runnerPs1`""
  Write-Host "[后台切换] 补丁已就绪并校验通过，正在通过任务计划程序创建交互式更新任务 ($taskName)..."
  & schtasks.exe /Create /TN $taskName /TR $tr /SC ONCE /ST 23:59 /IT /F | Out-Null
  if ($LASTEXITCODE -ne 0) {
    throw "创建任务计划失败 (退出码 $LASTEXITCODE)"
  }
  & schtasks.exe /Run /TN $taskName | Out-Null
  if ($LASTEXITCODE -ne 0) {
    & schtasks.exe /Delete /TN $taskName /F 2>$null | Out-Null
    throw "触发任务计划失败 (退出码 $LASTEXITCODE)"
  }
  Write-Host "[已启动] Antigravity 将在 2 秒后自动重启并应用 $applyLabel（日志：$logFile）！"
  exit 0
}

if (-not $NoPrompt) {
  Write-Host ''
  Write-Host "准备安装 $applyLabel（需要关闭当前 Antigravity，请先保存未保存的工作）。"
  Write-Host '按回车键继续，或按 Ctrl+C 取消...'
  [void](Read-Host)
}

Stop-AntigravityProcesses
Apply-VerifiedPatch -Paths $paths -PatchPath $patchPathToApply -ClientNorm $clientNorm

if (-not $NoStart -and (Test-Path -LiteralPath $paths.ExePath -PathType Leaf)) {
  Write-Host '[启动] 正在重新启动 Antigravity...'
  Start-Process -FilePath $paths.ExePath
}
exit 0
