@echo off
rem Self-test fixture. Stands in for guard-secrets: blocks (exit 2) when the event names .env.
findstr /i /c:".env" >nul
if %errorlevel%==0 (
  echo [fixture guard-secrets] blocked 1>&2
  exit /b 2
)
exit /b 0
