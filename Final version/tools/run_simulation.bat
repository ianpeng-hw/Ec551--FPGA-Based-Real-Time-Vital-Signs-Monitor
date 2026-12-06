@echo off
setlocal DisableDelayedExpansion
set "EC551_FAILED="
set "EC551_PUSHED="
set "EC551_CURRENT_LOG="
set "EC551_LOGS="
set "EC551_STAGE=environment initialization"
set "EC551_FAILURE_REASON=Environment initialization failed. Read the [env] error above."
echo [sim 1/5] Initializing the Vivado 2024.1 environment.
call "%~dp0env_vivado.bat"
if errorlevel 1 goto fail

set "EC551_STAGE=simulation log directory"
set "EC551_FAILURE_REASON=Could not create the simulation log directory."
set "EC551_LOGS=%EC551_BUNDLE%\vivado\simulation_logs"
echo [sim 2/5] Preparing logs: %EC551_LOGS%
rem Check the resulting directory, not a stale status after a skipped MKDIR.
if exist "%EC551_LOGS%\" goto logs_ready
cmd /d /c exit 0
mkdir "%EC551_LOGS%"
if errorlevel 1 goto fail
:logs_ready
if not exist "%EC551_LOGS%\" goto fail

set "EC551_STAGE=entering the RTL directory"
set "EC551_FAILURE_REASON=The bundle rtl directory is missing or inaccessible."
echo [sim 3/5] Entering RTL directory: %EC551_BUNDLE%\rtl
rem data/*.mem paths in the testbenches are intentionally relative to rtl/.
cmd /d /c exit 0
pushd "%EC551_BUNDLE%\rtl"
if errorlevel 1 goto fail
set "EC551_PUSHED=1"
set "EC551_TEST_COUNT=0"
set "EC551_RTL_COUNT=0"

echo [sim 4/5] Compiling RTL sources.
for %%F in (*.v *.sv) do if exist "%%F" call :compile_rtl "%%F"
if defined EC551_FAILED goto fail
set "EC551_STAGE=RTL source discovery"
set "EC551_FAILURE_REASON=No .v or .sv RTL sources were found in the bundle rtl directory."
if "%EC551_RTL_COUNT%"=="0" goto fail
set "EC551_STAGE=testbench discovery"
set "EC551_FAILURE_REASON=No tests/tb_*.sv testbenches were found."
if not exist "..\tests\tb_*.sv" goto fail

echo [sim 5/5] Running every self-checking testbench.
for %%T in ("..\tests\tb_*.sv") do call :run_test "%%~fT" "%%~nT"
if defined EC551_FAILED goto fail
popd
set "EC551_PUSHED="
echo ALL %EC551_TEST_COUNT% SELF-CHECKING TESTBENCHES PASSED.
echo Logs: %EC551_LOGS%
if /I not "%EC551_NO_PAUSE%"=="1" pause
exit /b 0

:compile_rtl
if defined EC551_FAILED exit /b 1
set "EC551_STAGE=RTL compilation: %~1"
set "EC551_FAILURE_REASON=xvlog failed to compile this RTL source."
set "EC551_CURRENT_LOG=%EC551_LOGS%\compile_%~n1.log"
echo [sim] Compiling RTL: %~1
rem The supplied RTL is valid SystemVerilog; compile both .v and .sv consistently.
cmd /d /c exit 0
call xvlog -sv -i . -log "%EC551_CURRENT_LOG%" "%~1"
if errorlevel 1 goto mark_failed
set /a EC551_RTL_COUNT+=1 >nul
exit /b 0

:run_test
if defined EC551_FAILED exit /b 1
set "EC551_STAGE=testbench compilation: %~2"
set "EC551_FAILURE_REASON=xvlog failed to compile this testbench."
set "EC551_CURRENT_LOG=%EC551_LOGS%\%~2_compile.log"
echo [sim] Compiling testbench: %~2
cmd /d /c exit 0
call xvlog -sv -i . -log "%EC551_CURRENT_LOG%" "%~1"
if errorlevel 1 goto mark_failed
set "EC551_STAGE=elaboration: %~2"
set "EC551_FAILURE_REASON=xelab failed to elaborate this testbench."
set "EC551_CURRENT_LOG=%EC551_LOGS%\%~2_elaborate.log"
echo [sim] Elaborating: %~2
rem Force a consistent timescale for modules lacking a timescale directive.
cmd /d /c exit 0
call xelab "work.%~2" -s "%~2_sim" -debug typical -timescale 1ns/1ps -override_timeunit -override_timeprecision -log "%EC551_CURRENT_LOG%"
if errorlevel 1 goto mark_failed
set "EC551_STAGE=simulation: %~2"
set "EC551_FAILURE_REASON=xsim failed while running this testbench."
set "EC551_CURRENT_LOG=%EC551_LOGS%\%~2_run.log"
echo [sim] Running: %~2
cmd /d /c exit 0
call xsim "%~2_sim" -runall -log "%EC551_CURRENT_LOG%"
if errorlevel 1 goto mark_failed

set "EC551_STAGE=checking simulation results: %~2"
set "EC551_FAILURE_REASON=xsim did not produce the expected simulation log."
if not exist "%EC551_CURRENT_LOG%" goto mark_failed
rem Some simulator failures can reach $finish with a zero process exit code.
findstr /I /C:"Fatal:" /C:"FATAL ERROR" /C:"Error:" "%EC551_CURRENT_LOG%" >nul
if errorlevel 2 goto log_read_failed
if not errorlevel 1 goto reported_simulation_error
set "EC551_FAILURE_REASON=The simulation log has no PASS message, or the log could not be read."
findstr /C:"PASS" "%EC551_CURRENT_LOG%" >nul
if errorlevel 1 goto mark_failed
set "EC551_FAILURE_REASON=The simulation log has no normal $finish message, or the log could not be read."
findstr /C:"$finish called" "%EC551_CURRENT_LOG%" >nul
if errorlevel 1 goto mark_failed
set /a EC551_TEST_COUNT+=1 >nul
echo [sim] PASS: %~2
exit /b 0

:reported_simulation_error
set "EC551_FAILURE_REASON=The simulation log reports an error or fatal failure."
goto mark_failed
:log_read_failed
set "EC551_FAILURE_REASON=The simulation log could not be read by findstr."
:mark_failed
set "EC551_FAILED=1"
exit /b 1
:fail
if defined EC551_PUSHED popd
echo SIMULATION FAILED at: %EC551_STAGE%
echo Reason: %EC551_FAILURE_REASON%
if defined EC551_CURRENT_LOG echo Relevant log: %EC551_CURRENT_LOG%
if defined EC551_LOGS echo Simulation logs: %EC551_LOGS%
if /I not "%EC551_NO_PAUSE%"=="1" pause
exit /b 1
