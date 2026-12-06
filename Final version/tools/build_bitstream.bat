@echo off
setlocal DisableDelayedExpansion
call "%~dp0env_vivado.bat"
if errorlevel 1 goto fail
pushd "%EC551_BUNDLE%"
if errorlevel 1 goto fail
call vivado -mode batch -source "%EC551_BUNDLE%\tools\build_bitstream.tcl" -log build_bitstream.log -journal build_bitstream.jou
set "EC551_RESULT=%ERRORLEVEL%"
popd
if not "%EC551_RESULT%"=="0" goto fail
echo Build completed. Read vivado\reports before programming your board.
echo Bitstream: vivado\ppg_integrated\ppg_integrated.runs\impl_1\max30102_filtered_top.bit
if /I not "%EC551_NO_PAUSE%"=="1" pause
exit /b 0
:fail
echo Build failed. Do not use a stale bitstream from an earlier run.
echo Read build_bitstream.log and vivado\reports for the first failure.
if /I not "%EC551_NO_PAUSE%"=="1" pause
exit /b 1
