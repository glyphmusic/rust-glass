@echo off
setlocal
cd /d "%~dp0"
set "WGPU_BACKEND=dx12"
if not exist "target\release\templates.exe" (
    set "PATH=%USERPROFILE%\.cargo\bin;%PATH%"
    cargo build --release --bin templates || exit /b 1
)
start "" "target\release\templates.exe"
