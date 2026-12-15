@echo off
REM Double-click to run the local kernel build inside WSL (Ubuntu).
REM Requires WSL2 + an Ubuntu distro. Output zip goes to ~/lavender-build/dist inside WSL.
wsl.exe bash /mnt/e/chinese/lavender-kernel-build/local-build/build-in-wsl.sh
echo.
echo Exit code: %errorlevel%
pause
