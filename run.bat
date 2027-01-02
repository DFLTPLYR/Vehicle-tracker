@echo off
cd /d "%~dp0"
set "PATH=%~dp0;%PATH%"
set "ORT_DYLIB_PATH=%~dp0onnxruntime.dll"
car-counter.exe config\default.toml
pause
