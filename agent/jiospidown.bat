@echo off
setlocal
where node >nul 2>&1 || (
  echo Node.js 20+ is required: https://nodejs.org/
  pause
  exit /b 1
)
node "%~dp0index.mjs" %*
