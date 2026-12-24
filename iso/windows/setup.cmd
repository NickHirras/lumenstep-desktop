@echo off
rem SPDX-License-Identifier: GPL-2.0-or-later
rem Runs once, at the first sign-in of the test Windows. It installs the agent
rem that later runs commands from a disc the test host attaches, then shuts
rem Windows down completely so the drive is ready to share.
mkdir C:\lumentest 2>nul
copy /y "%~dp0agent.cmd" C:\lumentest\agent.cmd >nul
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run /v LumenTest /t REG_SZ /d "cmd /k C:\lumentest\agent.cmd" /f >nul
rem What this machine can do about sleep, for the test log.
powercfg /a > C:\lumentest\power.txt 2>&1
type C:\lumentest\power.txt
echo LUMENTEST WINDOWS IS SET UP
rem A complete shutdown, not the hybrid one the Start menu performs.
shutdown /s /t 20 /c "LumenStep test: Windows is set up"
