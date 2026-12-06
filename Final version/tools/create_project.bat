@echo off
setlocal DisableDelayedExpansion
call "%~dp0env_vivado.bat"
if errorlevel 1 goto fail
pushd "%EC551_BUNDLE%"
if errorlevel 1 goto fail
call vivado -mode batch -source "%EC551_BUNDLE%\tools\create_project.tcl" -log create_project.log -journal create_project.jou
set "EC551_RESULT=%ERRORLEVEL%"
popd
if not "%EC551_RESULT%"=="0" goto fail
echo Project ready: %EC551_BUNDLE%\vivado\ppg_integrated\ppg_integrated.xpr
if /I not "%EC551_NO_PAUSE%"=="1" pause
exit /b 0
:fail
echo Project creation failed. Read the first error above and create_project.log.
if /I not "%EC551_NO_PAUSE%"=="1" pause
exit /b 1
