#Requires -Version 5.1
<#
  Builds the MediaStudio Windows x64 release locally on a Windows machine.

  Usage (from a normal PowerShell prompt, Visual Studio "Desktop development
  with C++" installed, Flutter on PATH):
      powershell -ExecutionPolicy Bypass -File .\scripts\build_windows.ps1

  Produces:
      releases\MediaStudio-Windows-x64\mediastudio-windows-x64.zip
      releases\setup-windows\mediastudio-windows-x64.zip
#>

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (Test-Path (Join-Path $ScriptDir "app")) {
    $Root = $ScriptDir
} else {
    $Root = Resolve-Path (Join-Path $ScriptDir "..")
}
$AppDir = Join-Path $Root "app"
$OutDir = Join-Path $Root "releases\MediaStudio-Windows-x64"
$WindowsOut = Join-Path $OutDir "mediastudio-windows-x64.zip"
$SetupDir = Join-Path $Root "releases\setup-windows"
$SetupZip = Join-Path $SetupDir "mediastudio-windows-x64.zip"
$SetupScript = Join-Path $Root "setup_and_install.py"
$YtDlpUrl = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe"
$FfmpegZipUrl = "https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip"

function Write-Step([string]$Message) {
    Write-Host "==> $Message" -ForegroundColor Cyan
}

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw "flutter was not found on PATH. Install Flutter and reopen the terminal."
}

Write-Step "flutter pub get"
Push-Location $AppDir
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw "flutter pub get failed." }

    Write-Step "flutter build windows --release"
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "flutter build windows --release failed." }
} finally {
    Pop-Location
}

$ReleaseDir = Join-Path $AppDir "build\windows\x64\runner\Release"
if (-not (Test-Path (Join-Path $ReleaseDir "mediastudio.exe"))) {
    throw "Expected mediastudio.exe was not produced at $ReleaseDir."
}

$YtDlpPath = Join-Path $ReleaseDir "yt-dlp.exe"
if (-not (Test-Path $YtDlpPath)) {
    Write-Step "Downloading yt-dlp.exe"
    Invoke-WebRequest -Uri $YtDlpUrl -OutFile $YtDlpPath -UseBasicParsing
} else {
    Write-Step "yt-dlp.exe already present"
}

$FfmpegPath = Join-Path $ReleaseDir "ffmpeg.exe"
$FfprobePath = Join-Path $ReleaseDir "ffprobe.exe"
if (-not (Test-Path $FfmpegPath) -or -not (Test-Path $FfprobePath)) {
    Write-Step "Downloading ffmpeg.exe / ffprobe.exe (essentials build)"
    $TempRoot = Join-Path $env:TEMP ("mediastudio-ffmpeg-" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $TempRoot | Out-Null
    try {
        $FfmpegZip = Join-Path $TempRoot "ffmpeg.zip"
        Invoke-WebRequest -Uri $FfmpegZipUrl -OutFile $FfmpegZip -UseBasicParsing
        Expand-Archive -Path $FfmpegZip -DestinationPath $TempRoot -Force
        $Extracted = Get-ChildItem -Path $TempRoot -Recurse -Filter "ffmpeg.exe" |
            Select-Object -First 1
        if (-not $Extracted) { throw "ffmpeg.exe was not found in the downloaded archive." }
        Copy-Item $Extracted.FullName $FfmpegPath -Force
        $Ffprobe = Get-ChildItem -Path $TempRoot -Recurse -Filter "ffprobe.exe" |
            Select-Object -First 1
        if ($Ffprobe) {
            Copy-Item $Ffprobe.FullName $FfprobePath -Force
        }
    } finally {
        Remove-Item -Recurse -Force $TempRoot -ErrorAction SilentlyContinue
    }
} else {
    Write-Step "ffmpeg.exe / ffprobe.exe already present"
}

Write-Step "Packaging $ReleaseDir"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
if (Test-Path $WindowsOut) { Remove-Item $WindowsOut -Force }
Compress-Archive -Path (Join-Path $ReleaseDir "*") -DestinationPath $WindowsOut -Force

New-Item -ItemType Directory -Force -Path $SetupDir | Out-Null
Copy-Item $WindowsOut $SetupZip -Force
if (Test-Path $SetupScript) {
    Copy-Item $SetupScript $OutDir -Force
    Copy-Item $SetupScript $SetupDir -Force
}

Write-Step "Done"
Write-Host "  $WindowsOut"
if (Test-Path $SetupZip) { Write-Host "  $SetupZip" }
Get-Item $WindowsOut | Select-Object FullName, Length, LastWriteTime | Format-List
