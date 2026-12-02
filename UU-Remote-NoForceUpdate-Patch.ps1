#Requires -Version 5.1
<#
.SYNOPSIS
  UU远程 PC版 去强制更新补丁（通用版，全版本通杀）
.DESCRIPTION
  原理：UU远程上报给服务端的版本号（请求头 X-Param-VN / X-Param-VC、
  nrd_version 参数、UA）就是程序自身的版本号，服务端拿它和最新版比较，
  低了就弹强制更新。本脚本把安装目录下 7 个主程序文件里的版本号统一改成
  同长度的全 9 版本（例如 4.48.1.5606 -> 9.99.9.9999），等长替换，不破坏
  文件结构。改完之后服务端看到的是一个比最新版还新的版本，不再推强制更新。

  通用逻辑：脚本不写死版本号，而是从每个文件的版本资源里自动读取当前版本
  （FileVersion / ProductVersion），再生成同长度的全 9 版本去替换。
  所以不管以后官方出 4.49、4.50 还是 5.x，只要版本号格式还是 x.y.z.w，
  这个脚本都能用。

  改动覆盖：文本版本号（ASCII + UTF-16）+ 版本资源里的数字版本号
  （FileVersion / ProductVersion 的数值部分）。

  使用方法：先正常安装官方 UU远程，然后右键本脚本 -> 以管理员身份运行。
  脚本会自动找安装目录、停掉相关进程和服务、备份原文件（.bak）、打补丁并逐个核对。
  恢复：把各文件的 .bak 改回原名即可。
#>
param(
    [string]$InstallDir = "",
    [switch]$SkipAdminCheck
)

$ErrorActionPreference = "Stop"

# ---------------- 基础检查 ----------------
if (-not $SkipAdminCheck) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Host "请右键本脚本，选择「以管理员身份运行」。" -ForegroundColor Red
        Read-Host "按回车退出"
        exit 1
    }
}

# ---------------- 找安装目录 ----------------
function Find-InstallDir {
    # 1) 注册表卸载信息
    foreach ($root in "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall", "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall") {
        if (-not (Test-Path $root)) { continue }
        foreach ($key in Get-ChildItem $root -ErrorAction SilentlyContinue) {
            $name = (Get-ItemProperty -Path $key.PSPath -Name "DisplayName" -ErrorAction SilentlyContinue).DisplayName
            if ($name -and ($name -match "UU远程|UURemote|GameViewer")) {
                $loc = (Get-ItemProperty -Path $key.PSPath -Name "InstallLocation" -ErrorAction SilentlyContinue).InstallLocation
                if ($loc -and (Test-Path (Join-Path $loc "GameViewer.exe"))) { return $loc }
            }
        }
    }
    # 2) 常见路径
    foreach ($p in @(
        "${env:ProgramFiles}\Netease\UURemote",
        "${env:ProgramFiles(x86)}\Netease\UURemote",
        "${env:ProgramFiles}\UURemote",
        "${env:ProgramFiles(x86)}\UURemote",
        "$env:LOCALAPPDATA\Netease\UURemote"
    )) {
        if ($p -and (Test-Path (Join-Path $p "GameViewer.exe"))) { return $p }
    }
    # 3) 让用户输入
    Write-Host "没有自动找到 UU远程 的安装目录。" -ForegroundColor Yellow
    Write-Host "请把安装目录粘贴进来，例如：C:\Program Files (x86)\Netease\UURemote"
    return (Read-Host "安装目录").Trim('"').Trim()
}

if (-not $InstallDir) { $InstallDir = Find-InstallDir }
if (-not $InstallDir -or -not (Test-Path (Join-Path $InstallDir "GameViewer.exe"))) {
    Write-Host "安装目录无效，找不到 GameViewer.exe：$InstallDir" -ForegroundColor Red
    Read-Host "按回车退出"
    exit 1
}
Write-Host "安装目录：$InstallDir"

# ---------------- 停掉相关进程和服务 ----------------
$TargetFiles = @("GameViewer.exe", "GameViewerServer.exe", "GameViewerHealthd.exe", "GameViewerLauncher.exe", "Upgrade.exe", "cleanup_utils.exe", "uuyc-cli.exe")
$ProcessNames = @("GameViewer", "GameViewerServer", "GameViewerHealthd", "GameViewerLauncher", "Upgrade", "cleanup_utils", "uuyc-cli")

try {
    $svc = Get-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq "Running") {
        Write-Host "正在停止 GameViewerService 服务..."
        Stop-Service -Name "GameViewerService" -Force -ErrorAction SilentlyContinue
        $script:ServiceWasRunning = $true
    }
} catch { }
foreach ($pn in $ProcessNames) {
    Get-Process -Name $pn -ErrorAction SilentlyContinue | ForEach-Object {
        try { $_.Kill(); Write-Host "已结束进程：$pn" } catch { }
    }
}
Start-Sleep -Seconds 2

# ---------------- 字节处理工具 ----------------
function Find-Bytes {
    param([byte[]]$Data, [byte[]]$Pattern)
    $found = New-Object System.Collections.Generic.List[int]
    if ($null -eq $Pattern -or $Pattern.Length -eq 0 -or $Data.Length -lt $Pattern.Length) { return $found }
    $i = 0
    while ($i -le $Data.Length - $Pattern.Length) {
        $j = [Array]::IndexOf($Data, $Pattern[0], $i)
        if ($j -lt 0 -or $j -gt $Data.Length - $Pattern.Length) { break }
        $match = $true
        for ($k = 1; $k -lt $Pattern.Length; $k++) {
            if ($Data[$j + $k] -ne $Pattern[$k]) { $match = $false; break }
        }
        if ($match) { $found.Add($j); $i = $j + $Pattern.Length } else { $i = $j + 1 }
    }
    return $found
}

function Replace-Bytes {
    param([byte[]]$Data, [byte[]]$Old, [byte[]]$New)
    $hits = Find-Bytes -Data $Data -Pattern $Old
    foreach ($pos in $hits) { [Array]::Copy($New, 0, $Data, $pos, $New.Length) }
    return $hits.Count
}

# ---------------- 版本号通用逻辑 ----------------
function Get-MaxVersionString {
    # 每个数字段换成等长的 9，例如 4.48.1.5606 -> 9.99.9.9999；5.12.3.9876 -> 9.99.9.9999
    param([string]$Version)
    $parts = $Version -split '\.'
    $maxParts = foreach ($p in $parts) { '9' * $p.Length }
    return ($maxParts -join '.')
}

function Get-VersionComponents {
    # 版本号转 4 个整数（不足补 0），例如 4.48.1.5606 -> 4,48,1,5606
    param([string]$Version)
    $parts = $Version -split '\.'
    $nums = @()
    foreach ($p in $parts) {
        $n = 0
        [int]::TryParse($p, [ref]$n) | Out-Null
        $nums += $n
    }
    while ($nums.Count -lt 4) { $nums += 0 }
    return $nums[0..3]
}

function Build-NumericPattern {
    # 版本资源的数字版本号：签名 + 结构版本 + FileVersionMS/LS + ProductVersionMS/LS（共 28 字节）
    param([int[]]$FileComps, [int[]]$ProdComps)
    $bytes = New-Object System.Collections.Generic.List[byte]
    $bytes.AddRange([byte[]]@(0xBD, 0x04, 0xEF, 0xFE))
    $bytes.AddRange([byte[]]@(0x00, 0x00, 0x01, 0x00))
    $bytes.AddRange([BitConverter]::GetBytes(($FileComps[0] -shl 16) -bor $FileComps[1]))
    $bytes.AddRange([BitConverter]::GetBytes(($FileComps[2] -shl 16) -bor $FileComps[3]))
    $bytes.AddRange([BitConverter]::GetBytes(($ProdComps[0] -shl 16) -bor $ProdComps[1]))
    $bytes.AddRange([BitConverter]::GetBytes(($ProdComps[2] -shl 16) -bor $ProdComps[3]))
    return $bytes.ToArray()
}

function Get-VersionFromResource {
    # 从文件的版本资源里读 FileVersion / ProductVersion 字符串（纯字节解析，不依赖系统 API）
    # 找到 UTF-16 的 "FileVersion\0" / "ProductVersion\0" 键，跳过对齐填充，读出后面的值
    param([byte[]]$Data)
    $result = @{ FileVersion = $null; ProductVersion = $null }
    foreach ($label in @("FileVersion", "ProductVersion")) {
        $keyBytes = [System.Text.Encoding]::Unicode.GetBytes($label)
        $keyWithNull = $keyBytes + [byte[]]@(0, 0)
        $hits = Find-Bytes -Data $Data -Pattern $keyWithNull
        if ($hits.Count -eq 0) { continue }
        $p = $hits[0] + $keyWithNull.Length
        # 跳过对齐填充（0~8 个 0 字节，按 2 字节步进）
        $skipped = 0
        while ($skipped -lt 8 -and $p + 1 -lt $Data.Length -and $Data[$p] -eq 0 -and $Data[$p + 1] -eq 0) {
            $p += 2; $skipped += 2
        }
        # 读 UTF-16 字符串直到 0 结束
        $chars = New-Object System.Text.StringBuilder
        while ($p + 1 -lt $Data.Length -and $chars.Length -lt 64) {
            $code = $Data[$p] -bor ($Data[$p + 1] -shl 8)
            if ($code -eq 0) { break }
            [void]$chars.Append([char]$code)
            $p += 2
        }
        $val = $chars.ToString()
        if ($val -match '^\d+(\.\d+){1,3}$') { $result[$label] = $val }
    }
    return $result
}

# ---------------- 打补丁 ----------------
$success = 0
$failed = 0
$refFileVer = $null
$refProdVer = $null

foreach ($file in $TargetFiles) {
    $path = Join-Path $InstallDir $file
    if (-not (Test-Path $path)) {
        Write-Host "跳过（不存在）：$file" -ForegroundColor Yellow
        continue
    }
    try {
        $data = [System.IO.File]::ReadAllBytes($path)
        $ver = Get-VersionFromResource -Data $data
        $fileVer = $ver.FileVersion
        $prodVer = $ver.ProductVersion
        if (-not $fileVer -and -not $prodVer) {
            # 本文件没有版本资源（例如 cleanup_utils.exe），用之前检测到的版本
            $fileVer = $refFileVer
            $prodVer = $refProdVer
        }
        if (-not $fileVer -and -not $prodVer) {
            # 实在检测不到才用写死的旧版号兜底
            $fileVer = "4.48.1.5606"
            $prodVer = "4.48.1.5606"
        }
        if (-not $refFileVer -and $fileVer) { $refFileVer = $fileVer; $refProdVer = $prodVer }

        $newFileVer = Get-MaxVersionString -Version $fileVer
        $newProdVer = if ($prodVer) { Get-MaxVersionString -Version $prodVer } else { $newFileVer }

        $asciiCount = 0
        $utf16Count = 0
        $numCount = 0

        # 文本版本号：ASCII + UTF-16（FileVersion 和 ProductVersion 各处理一次）
        foreach ($pair in @(@($fileVer, $newFileVer), @($prodVer, $newProdVer))) {
            $old = $pair[0]; $new = $pair[1]
            if (-not $old -or $old -eq $new) { continue }
            $asciiCount += Replace-Bytes -Data $data -Old ([System.Text.Encoding]::ASCII.GetBytes($old)) -New ([System.Text.Encoding]::ASCII.GetBytes($new))
            $utf16Count += Replace-Bytes -Data $data -Old ([System.Text.Encoding]::Unicode.GetBytes($old)) -New ([System.Text.Encoding]::Unicode.GetBytes($new))
        }
        # 如果完整版号的 ASCII 一处都没找到，试试三段式（有的程序上报的常量会省略最后一段）
        if ($asciiCount -eq 0 -and $fileVer -match '^(\d+\.\d+\.\d+)\.\d+$') {
            $short = $Matches[1]
            $newShort = Get-MaxVersionString -Version $short
            $asciiCount += Replace-Bytes -Data $data -Old ([System.Text.Encoding]::ASCII.GetBytes($short)) -New ([System.Text.Encoding]::ASCII.GetBytes($newShort))
        }

        # 数字版本号（版本资源里的数值部分）
        if ($fileVer -and $prodVer) {
            $oldNum = Build-NumericPattern -FileComps (Get-VersionComponents -Version $fileVer) -ProdComps (Get-VersionComponents -Version $prodVer)
            $newNum = Build-NumericPattern -FileComps (Get-VersionComponents -Version $newFileVer) -ProdComps (Get-VersionComponents -Version $newProdVer)
            $numCount = Replace-Bytes -Data $data -Old $oldNum -New $newNum
        }

        if ($asciiCount -eq 0 -and $utf16Count -eq 0 -and $numCount -eq 0) {
            Write-Host "未改动（可能已经是新版本或找不到版本号）：$file" -ForegroundColor Yellow
            $failed++
            continue
        }

        # 备份原文件（已有备份就不再覆盖）
        $bak = "$path.bak"
        if (-not (Test-Path $bak)) { Copy-Item $path $bak }

        [System.IO.File]::WriteAllBytes($path, $data)

        # 核对：旧版本号应该已经不存在
        $check = [System.IO.File]::ReadAllBytes($path)
        $leftover = 0
        $leftover += (Find-Bytes -Data $check -Pattern ([System.Text.Encoding]::ASCII.GetBytes($fileVer))).Count
        $leftover += (Find-Bytes -Data $check -Pattern ([System.Text.Encoding]::Unicode.GetBytes($fileVer))).Count
        if ($leftover -gt 0) {
            Write-Host "核对失败，旧版本号还有残留：$file" -ForegroundColor Red
            $failed++
            continue
        }

        $success++
        Write-Host "已打补丁：$file（$fileVer -> $newFileVer，文本 $asciiCount/$utf16Count 处，数字版本号 $numCount 处）"
    } catch {
        Write-Host "失败：$file，$($_.Exception.Message)" -ForegroundColor Red
        $failed++
    }
}

# ---------------- 恢复服务 ----------------
if ($script:ServiceWasRunning) {
    try {
        Start-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
        Write-Host "已恢复 GameViewerService 服务。"
    } catch { }
}

Write-Host ""
if ($failed -eq 0) {
    Write-Host "完成：$success 个文件已打补丁，失败 0 个。" -ForegroundColor Green
    Write-Host "现在启动 UU远程，版本号会显示为全 9 的版本，不会再提示强制更新。"
} else {
    Write-Host "完成：成功 $success 个，失败 $failed 个。请检查上面标红/标黄的行。" -ForegroundColor Yellow
}
Write-Host "恢复方法：先退出程序，把同目录下各文件的 .bak 改回原名即可。"
Read-Host "按回车退出"
