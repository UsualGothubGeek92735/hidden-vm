@echo off
rem hidden-vm one-shot Windows tuning. Double-click or run from the tools CD.
rem It needs Administrator rights, so it elevates itself.
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -Command "Start-Process '%~f0' -Verb RunAs"
    exit /b
)
powershell -ExecutionPolicy Bypass -File "%~dp0optimize-windows.ps1"
pause
