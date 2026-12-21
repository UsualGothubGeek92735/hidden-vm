@echo off
rem hidden-vm "unsupported mode" helper for Windows 11 setup
rem Run this from the setup error screen: Shift+F10, then D:\bypass.cmd
reg add "HKLM\SYSTEM\Setup\LabConfig" /v BypassTPMCheck /t REG_DWORD /d 1 /f
reg add "HKLM\SYSTEM\Setup\LabConfig" /v BypassSecureBootCheck /t REG_DWORD /d 1 /f
reg add "HKLM\SYSTEM\Setup\LabConfig" /v BypassRAMCheck /t REG_DWORD /d 1 /f
reg add "HKLM\SYSTEM\Setup\LabConfig" /v BypassCPUCheck /t REG_DWORD /d 1 /f
echo.
echo Windows 11 hardware checks bypassed (TPM, Secure Boot, RAM, CPU).
echo Close this window, click "Back" and retry the installation.
pause
