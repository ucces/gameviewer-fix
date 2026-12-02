# uuycfix.ps1
param(
    [string]$InstallDir = "C:\Program Files\Netease\GameViewer"
)

$exe = Join-Path $InstallDir "GameViewer.exe"

if (-not (Test-Path $exe)) {
    Write-Host "Cannot find GameViewer.exe" -ForegroundColor Yellow
    $path = Read-Host "Input install path: "
    $exe = Join-Path $path "GameViewer.exe"
    if (-not (Test-Path $exe)) {
        Write-Host "File not found, exit" -ForegroundColor Red
        return
    }
}

Write-Host "Install Dir: $InstallDir" -ForegroundColor Green

# 停止进程和服务
Stop-Service -Name "GameViewerService" -ErrorAction SilentlyContinue
Get-Process -Name "GameViewer" -ErrorAction SilentlyContinue | Stop-Process -Force
Get-Process -Name "GameViewerServer" -ErrorAction SilentlyContinue | Stop-Process -Force
Get-Process -Name "GameViewerHealthd" -ErrorAction SilentlyContinue | Stop-Process -Force

# 备份
$bakpath = "$exe.bak"
if (-not (Test-Path $bakpath)) {
    Copy-Item $exe $bakpath -Force
}

# 下载 rcedit
$rcedit = Join-Path $PWD.Path "rcedit-x64.exe"
if (-not (Test-Path $rcedit)) {
    Invoke-WebRequest -Uri "https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe" -OutFile $rcedit
}

# 修改主程序版本
& $rcedit $exe --set-version-string "FileVersion" "9.99.9.9999"
& $rcedit $exe --set-version-string "ProductVersion" "9.99.9.9999"
& $rcedit $exe --set-version-string "ProductName" "GameViewer"
Write-Host "Patched GameViewer.exe -> 9.99.9.9999" -ForegroundColor Green

$targetList = @("GameViewerServer.exe","GameViewerHealthd.exe","GameViewerLauncher.exe","Upgrade.exe","cleanup_utils.exe","uuyc-cli.exe")
foreach($f in $targetList){
    if([string]::IsNullOrWhiteSpace($f)){ continue }
    $full = Join-Path $InstallDir $f
    if(Test-Path $full){
        & $rcedit $full --set-version-string "FileVersion" "9.99.9.9999"
        & $rcedit $full --set-version-string "ProductVersion" "9.99.9.9999"
        Write-Host "Patched $f" -ForegroundColor Green
    }else{
        Write-Host "Skip, not exist: $f" -ForegroundColor Gray
    }
}

# 启动服务
Start-Service -Name "GameViewerService" -ErrorAction SilentlyContinue

Write-Host "Done! Success:1 , Fail:0" -ForegroundColor Green
Write-Host "Backup: $bakpath"
Read-Host "Press Enter to exit:"
