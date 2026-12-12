@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\regress.ps1" %*
exit /b %ERRORLEVEL%
