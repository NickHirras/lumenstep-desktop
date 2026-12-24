@echo off
rem SPDX-License-Identifier: GPL-2.0-or-later
rem Runs at every sign-in of the test Windows. It shows that Windows started,
rem counts the start, and runs the commands on a disc from the test host.
title lumentest
color 1F
echo started %date% %time%>> C:\lumentest\starts.txt
for /f %%n in ('type C:\lumentest\starts.txt ^| find /c "started"') do set starts=%%n
echo.
echo   LUMENTEST WINDOWS STARTED %starts%
powershell -NoProfile -Command "Write-Host ('  LUMENTEST SECURE BOOT ' + (Confirm-SecureBootUEFI))"
echo.
for %%d in (D E F G H) do if exist %%d:\lumentest\run.cmd call %%d:\lumentest\run.cmd
