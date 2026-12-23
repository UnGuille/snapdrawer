@echo off
rem Double-click to publish a new SnapDrawer version on GitHub.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Publish.ps1" %*
pause
