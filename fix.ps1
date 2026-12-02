#Requires -Version 5.1
param(
    [string]$InstallDir = "",
    [switch]$SkipAdminCheck
)
$ErrorActionPreference = "Stop"

if (-not $SkipAdminCheck) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Host "Run as Administrator!" -ForegroundColor Red
        Read-Host "Press Enter to exit"
        exit 1
    }
}

function Find-InstallDir {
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
    foreach ($p in @(
        "${env:ProgramFiles}\Netease\UURemote",
        "${env:ProgramFiles(x86)}\Netease\UURemote",
        "${env:ProgramFiles}\UURemote",
        "${env:ProgramFiles(x86)}\UURemote",
        "$env:LOCALAPPDATA\Netease\UURemote"
    )) {
        if ($p -and (Test-Path (Join-Path $p "GameViewer.exe"))) { return $p }
    }
    Write-Host "Cannot find install folder." -ForegroundColor Yellow
    Write-Host "Paste install path, example: C:\Program Files (x86)\Netease\UURemote"
    return (Read-Host "Path").Trim('"').Trim()
}

if (-not $InstallDir) { $InstallDir = Find-InstallDir }
if (-not $InstallDir -or -not (Test-Path (Join-Path $InstallDir "GameViewer.exe"))) {
    Write-Host "Invalid path: $InstallDir" -ForegroundColor Red
    Read-Host "Press Enter to exit"
    exit 1
}
Write-Host "Install Dir: $InstallDir"

$TargetFiles = @("GameViewer.exe", "GameViewerServer.exe", "GameViewerHealthd.exe", "GameViewerLauncher.exe", "Upgrade.exe", "cleanup_utils.exe", "uuyc-cli.exe")
$ProcessNames = @("GameViewer", "GameViewerServer", "GameViewerHealthd", "GameViewerLauncher", "Upgrade", "cleanup_utils", "uuyc-cli")

$ServiceWasRunning = $false
try {
    $svc = Get-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq "Running") {
        Write-Host "Stopping GameViewerService..."
        Stop-Service -Name "GameViewerService" -Force -ErrorAction SilentlyContinue
        $ServiceWasRunning = $true
    }
} catch {}
foreach ($pn in $ProcessNames) {
    Get-Process -Name $pn -ErrorAction SilentlyContinue | ForEach-Object {
        try { $_.Kill(); Write-Host "Killed process: $pn" } catch {}
    }
}
Start-Sleep -Seconds 2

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

function Get-MaxVersionString {
    param([string]$Version)
    $parts = $Version -split '\.'
    $maxParts = foreach ($p in $parts) { '9' * $p.Length }
    return ($maxParts -join '.')
}

function Get-VersionComponents {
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
    param([byte[]]$Data)
    $result = @{ FileVersion = $null; ProductVersion = $null }
    foreach ($label in @("FileVersion", "ProductVersion")) {
        $keyBytes = [System.Text.Encoding]::Unicode.GetBytes($label)
        $keyWithNull = $keyBytes + [byte[]]@(0, 0)
        $hits = Find-Bytes -Data $Data -Pattern $keyWithNull
        if ($hits.Count -eq 0) { continue }
        $p = $hits[0] + $keyWithNull.Length
        $skipped = 0
        while ($skipped -lt 8 -and $p + 1 -lt $Data.Length -and $Data[$p] -eq 0 -and $Data[$p + 1] -eq 0) {
            $p += 2; $skipped += 2
        }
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

$success = 0
$failed = 0
$refFileVer = $null
$refProdVer = $null

foreach ($file in $TargetFiles) {
    $path = Join-Path $InstallDir $file
    if (-not (Test-Path $path)) {
        Write-Host "Skip, not exist: $file" -ForegroundColor Yellow
        continue
    }
    try {
        $data = [System.IO.File]::ReadAllBytes($path)
        $ver = Get-VersionFromResource -Data $data
        $fileVer = $ver.FileVersion
        $prodVer = $ver.ProductVersion
        if (-not $fileVer -and -not $prodVer) {
            $fileVer = $refFileVer
            $prodVer = $refProdVer
        }
        if (-not $fileVer -and -not $prodVer) {
            $fileVer = "4.48.1.5606"
            $prodVer = "4.48.1.5606"
        }
        if (-not $refFileVer -and $fileVer) { $refFileVer = $fileVer; $refProdVer = $prodVer }

        $newFileVer = Get-MaxVersionString -Version $fileVer
        $newProdVer = if ($prodVer) { Get-MaxVersionString -Version $prodVer } else { $newFileVer }

        $asciiCount = 0
        $utf16Count = 0
        $numCount = 0

        foreach ($pair in @(@($fileVer, $newFileVer), @($prodVer, $newProdVer))) {
            $old = $pair[0]; $new = $pair[1]
            if (-not $old -or $old -eq $new) { continue }
            $asciiCount += Replace-Bytes -Data $data -Old ([System.Text.Encoding]::ASCII.GetBytes($old)) -New ([System.Text.Encoding]::ASCII.GetBytes($new))
            $utf16Count += Replace-Bytes -Data $data -Old ([System.Text.Encoding]::Unicode.GetBytes($old)) -New ([System.Text.Encoding]::Unicode.GetBytes($new))
        }
        if ($asciiCount -eq 0 -and $fileVer -match '^(\d+\.\d+\.\d+)\.\d+$') {
            $short = $Matches[1]
            $newShort = Get-MaxVersionString -Version $short
            $asciiCount += Replace-Bytes -Data $data -Old ([System.Text.Encoding]::ASCII.GetBytes($short)) -New ([System.Text.Encoding]::ASCII.GetBytes($newShort))
        }

        if ($fileVer -and $prodVer) {
            $oldNum = Build-NumericPattern -FileComps (Get-VersionComponents -Version $fileVer) -ProdComps (Get-VersionComponents -Version $prodVer)
            $newNum = Build-NumericPattern -FileComps (Get-VersionComponents -Version $newFileVer) -ProdComps (Get-VersionComponents -Version $newProdVer)
            $numCount = Replace-Bytes -Data $data -Old $oldNum -New $newNum
        }

        if ($asciiCount -eq 0 -and $utf16Count -eq 0 -and $numCount -eq 0) {
            Write-Host "No change, cannot find version string: $file" -ForegroundColor Yellow
            $failed++
            continue
        }

        $bak = "$path.bak"
        if (-not (Test-Path $bak)) { Copy-Item $path $bak }
        [System.IO.File]::WriteAllBytes($path, $data)

        $check = [System.IO.File]::ReadAllBytes($path)
        $leftover = 0
        $leftover += (Find-Bytes -Data $check -Pattern ([System.Text.Encoding]::ASCII.GetBytes($fileVer))).Count
        $leftover += (Find-Bytes -Data $check -Pattern ([System.Text.Encoding]::Unicode.GetBytes($fileVer))).Count
        if ($leftover -gt 0) {
            Write-Host "Verify fail, old version still exists: $file" -ForegroundColor Red
            $failed++
            continue
        }

        $success++
        Write-Host "Patched $file : $fileVer -> $newFileVer"
    } catch {
        Write-Host "Failed $file : $($_.Exception.Message)" -ForegroundColor Red
        $failed++
    }
}

if ($ServiceWasRunning) {
    try {
        Start-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
        Write-Host "Restart GameViewerService"
    } catch {}
}

Write-Host ""
if ($failed -eq 0) {
    Write-Host "Done! Success:$success , Fail:0" -ForegroundColor Green
} else {
    Write-Host "Done! Success:$success , Fail:$failed" -ForegroundColor Yellow
}
Write-Host "Recover: rename .bak file back to original name"
Read-Host "Press Enter to exit"
