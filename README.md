# gameviewer-fix
uu远程版本锁定

### uu远程版本锁定


## 完整脚本（直接复制，记事本另存为 `uuycfix_bin.ps1`，UTF8）
```powershell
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
```

### 运行（管理员PowerShell）
```powershell
cd C:\Users\？？？\Downloads
Set-ExecutionPolicy Bypass -Scope Process
.\uuycfix_bin.ps1 -BinDir "C:\Program Files\Netease\GameViewer\bin"
```

### 配套hosts继续加上
```
127.0.0.1 uu.update.netease.com
127.0.0.1 update.uuyc.netease.com
```
刷新dns：
```powershell
ipconfig /flushdns
```

### 恢复更新器的命令（以后想恢复的时候用）
```powershell
Rename-Item "C:\Program Files\Netease\GameViewer\bin\Upgrade.exe.disabled" "Upgrade.exe" -Force
```

> 优势：改名Upgrade 比 icacls 权限锁简单、不容易被UU服务自动修复，是这个版本最稳的硬阻断。
> 注意：如果UU启动的时候**校验文件完整性**，发现Upgrade不见了，可能直接弹窗强制重装，到时候只能hosts单扛。

