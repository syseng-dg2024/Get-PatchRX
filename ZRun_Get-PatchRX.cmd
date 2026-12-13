@echo off
cd /d "%~dp0"

REM Elevate if not admin
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Elevating to Administrator...
    powershell -NoProfile -Command "Start-Process cmd -ArgumentList '/c \"\"%~f0\"\"' -Verb RunAs"
    exit /b %ERRORLEVEL%
)

set "WORK=%~dp0"
set "APPROOT=%WORK%Get-PatchRX\"
set "PSD1=%APPROOT%Get-PatchRX.psd1"
set "URL=https://github.com/syseng-dg2024/Get-PatchRX/archive/refs/heads/main.zip"

REM Create the application folder
if not exist "%APPROOT%" mkdir "%APPROOT%"

REM Download if the module is missing
if not exist "%PSD1%" (
    echo Get-PatchRX not found. Downloading latest from GitHub...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; $a='%APPROOT%'; $z=Join-Path $a 'dl.zip'; $t=Join-Path $a 'dl_tmp'; Invoke-WebRequest -UseBasicParsing -Uri '%URL%' -OutFile $z; Expand-Archive $z -DestinationPath $t -Force; $p=(Get-ChildItem $t -Recurse -Filter Get-PatchRX.psd1 | Select-Object -First 1).Directory.FullName; Copy-Item (Join-Path $p '*') $a -Recurse -Force; Remove-Item $z,$t -Recurse -Force"
    if not exist "%PSD1%" (
        echo ERROR: Download or extract failed. Check internet access to github.com.
        pause
        exit /b 1
    )
)

REM Run in place
powershell.exe -ExecutionPolicy Bypass -NoProfile -Command "Import-Module -Force '%PSD1%'; Get-PatchRX"
exit /b %ERRORLEVEL%
