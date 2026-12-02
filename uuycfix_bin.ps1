param(
    [string]$BinDir = "C:\Program Files\Netease\GameViewer\bin"
)

$VersionTag = "9.99.9.9999"
$rcedit = Join-Path $PWD.Path "rcedit-x64.exe"

# 停止进程和服务
Stop-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
Get-Process -Name "GameViewer","GameViewerHealthd","GameViewerLauncher","GameViewerServer","Upgrade","uuyc-cli" -ErrorAction SilentlyContinue | Stop-Process -Force

# 下载rcedit
if (-not (Test-Path $rcedit)) {
    Invoke-WebRequest -Uri "https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe" -OutFile $rcedit
}

$targets = @(
    "GameViewer.exe",
    "GameViewerHealthd.exe",
    "GameViewerLauncher.exe",
    "GameViewerServer.exe"
)

foreach($f in $targets){
    $full = Join-Path $BinDir $f
    if(Test-Path $full){
        $bak = "$full.bak"
        if(-not (Test-Path $bak)){ Copy-Item $full $bak -Force }
        & $rcedit $full --set-file-version $VersionTag
        & $rcedit $full --set-product-version $VersionTag
        Write-Host "✅ Patched: $f" -ForegroundColor Green
    }else{
        Write-Host "⏭ Skip: $f 不存在" -ForegroundColor Gray
    }
}

# 直接废掉更新器：Upgrade.exe 改名
$upgradePath = Join-Path $BinDir "Upgrade.exe"
if(Test-Path $upgradePath){
    Rename-Item $upgradePath "Upgrade.exe.disabled" -Force
    Write-Host "🔒 Upgrade.exe 已重命名为 Upgrade.exe.disabled，更新器失效" -ForegroundColor Green
}

# 清空下载缓存
$UpdateCache = "C:\Program Files\Netease\GameViewer\Download"
if(Test-Path $UpdateCache){
    Remove-Item "$UpdateCache\*" -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "🧹 已清空Download更新缓存" -ForegroundColor Green
}

Start-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
Write-Host "`n完成！备份后缀 .bak，更新器已禁用" -ForegroundColor Green
Read-Host "回车退出"
