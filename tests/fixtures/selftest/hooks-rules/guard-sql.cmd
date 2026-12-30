@echo off
rem Self-test fixture. Stands in for guard-sql: blocks (exit 2) when the event names drop table or delete from.
findstr /i /c:"drop table" /c:"delete from" >nul
if %errorlevel%==0 (
  echo [fixture guard-sql] blocked 1>&2
  exit /b 2
)
exit /b 0
