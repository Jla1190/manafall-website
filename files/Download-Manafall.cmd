@echo off
setlocal
if not defined MANAFALL_DOWNLOADER_PS1_URL set "MANAFALL_DOWNLOADER_PS1_URL=https://jla1190.github.io/manafall-website/files/Download-Manafall.ps1"
set "PS1_URL=%MANAFALL_DOWNLOADER_PS1_URL%"
set "TMP_PS1=%TEMP%\Download-Manafall.ps1"
echo Manafall downloader
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; Invoke-WebRequest -UseBasicParsing -Uri '%PS1_URL%' -OutFile '%TMP_PS1%'; & '%TMP_PS1%' %*"
if errorlevel 1 (
  echo.
  echo Download failed. Read the message above.
  pause
)
endlocal
