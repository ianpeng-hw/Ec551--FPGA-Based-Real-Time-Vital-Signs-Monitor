@echo off
rem Called by the other launchers; intentionally keeps environment changes.
for %%I in ("%~dp0..") do set "EC551_BUNDLE=%%~fI"
echo [env 1/4] Checking bundle path: "%EC551_BUNDLE%"
where powershell.exe >nul
if errorlevel 1 goto no_powershell
powershell.exe -NoProfile -NonInteractive -Command "$p=$env:EC551_BUNDLE; if($p -notmatch '^[A-Za-z]:\\[A-Za-z0-9_\\.\-]+$' -or $p.Length -gt 120) { Write-Host 'Move the complete extracted bundle to C:\FPGA\EC551_Integrated_Demo.'; Write-Host 'Use a short ASCII path without spaces, parentheses, or special characters.'; Write-Host ('Current path: '+$p); exit 1 }; exit 0"
if errorlevel 1 goto path_check_failed

echo [env 2/4] Looking for Vivado on PATH.
where vivado.bat >nul
if not errorlevel 1 goto check_tools
if defined VIVADO_SETTINGS goto configured_settings
set "VIVADO_SETTINGS=C:\Xilinx\Vivado\2024.1\settings64.bat"
:configured_settings
echo [env] Loading settings: "%VIVADO_SETTINGS%"
if not exist "%VIVADO_SETTINGS%" goto missing_settings
rem WHERE can leave ERRORLEVEL=1; SET/IF/GOTO/settings64.bat may preserve it.
rem Clear that inherited status, then judge setup by the tools actually found.
cmd /d /c exit 0
call "%VIVADO_SETTINGS%"
@echo off
set "EC551_SETTINGS_STATUS=%ERRORLEVEL%"
echo [env] settings64.bat returned %EC551_SETTINGS_STATUS%; checking the configured tools.

:check_tools
echo [env 3/4] Checking Vivado, xvlog, xelab, and xsim.
set "EC551_MISSING_TOOL=vivado.bat"
where vivado.bat
if errorlevel 1 goto missing_tool
set "EC551_MISSING_TOOL=xvlog.bat"
where xvlog.bat
if errorlevel 1 goto missing_tool
set "EC551_MISSING_TOOL=xelab.bat"
where xelab.bat
if errorlevel 1 goto missing_tool
set "EC551_MISSING_TOOL=xsim.bat"
where xsim.bat
if errorlevel 1 goto missing_tool

echo [env 4/4] Checking the Vivado version.
rem Capture stdout once, display it, and leave stderr visible throughout.
set "EC551_VERSION_LOG=%TEMP%\ec551_vivado_version_%RANDOM%_%RANDOM%.txt"
cmd /d /c exit 0
call vivado -version >"%EC551_VERSION_LOG%"
set "EC551_VERSION_STATUS=%ERRORLEVEL%"
if not exist "%EC551_VERSION_LOG%" goto version_command_failed
type "%EC551_VERSION_LOG%"
rem A valid banner identifies the version even if the Windows wrapper returns 1.
rem The space and opening parenthesis prevent matching versions such as 2024.10.
findstr /I /L /C:"vivado v2024.1 (" "%EC551_VERSION_LOG%" >nul
if errorlevel 2 goto version_command_failed
if errorlevel 1 goto wrong_version
if not "%EC551_VERSION_STATUS%"=="0" echo NOTE [env 4/4]: vivado -version returned %EC551_VERSION_STATUS%, but its banner identifies Vivado 2024.1. Continuing.
del "%EC551_VERSION_LOG%"
echo [env] Vivado 2024.1 environment is ready.
exit /b 0

:path_check_failed
echo ERROR [env 1/4]: The bundle path check failed or PowerShell could not run.
echo Move the complete bundle to C:\FPGA\EC551_Integrated_Demo and retry.
exit /b 1
:missing_settings
echo ERROR [env 2/4]: The settings file does not exist: "%VIVADO_SETTINGS%"
echo Install Vivado 2024.1 with Artix-7 device support, or start its command prompt.
echo For a custom install, set VIVADO_SETTINGS to its settings64.bat and retry.
exit /b 1
:missing_tool
echo ERROR [env 3/4]: Required tool %EC551_MISSING_TOOL% was not found on PATH.
echo Install Vivado 2024.1 with its simulator, or start the Vivado 2024.1 command prompt.
echo For a custom install, set VIVADO_SETTINGS to its settings64.bat and retry.
exit /b 1
:version_command_failed
echo ERROR [env 4/4]: vivado -version did not produce a readable version log; wrapper exit code %EC551_VERSION_STATUS%.
echo Check the error above. Version stdout, if written: "%EC551_VERSION_LOG%"
exit /b 1
:wrong_version
echo ERROR [env 4/4]: No Vivado 2024.1 version banner was found; wrapper exit code %EC551_VERSION_STATUS%.
echo Start the Vivado 2024.1 command prompt. Version output: "%EC551_VERSION_LOG%"
exit /b 1
:no_powershell
echo ERROR [env 1/4]: Windows PowerShell was not found on PATH.
echo Windows PowerShell is required for the bundle path check.
exit /b 1
