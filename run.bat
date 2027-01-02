@echo off
cd /d "%~dp0"
set "PATH=%~dp0;%PATH%"
set "ORT_DYLIB_PATH=%~dp0onnxruntime.dll"
if exist "%~dp0mediamtx.exe" (
  start "" /b "%~dp0mediamtx.exe"
  timeout /t 1 /nobreak >nul
)
car-counter.exe config\default.toml
if exist "%~dp0mediamtx.exe" taskkill /im mediamtx.exe /f >nul 2>&1
pause
