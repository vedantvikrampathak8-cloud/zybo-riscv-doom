@echo off
setlocal EnableExtensions
cd /d "%~dp0"
title Doom on Zybo

rem doom.bat [zybo^|z7-10^|z7-20] [run^|flash^|sd]      no arguments: asks
set "BOARD=%~1"
set "MODE=%~2"
if defined BOARD goto have_board
echo.
echo  Which board do you have? (printed on the board)
echo    1  ZYBO
echo    2  ZYBO Z7-10
echo    3  ZYBO Z7-20
set "N="
set /p "N=Number: "
if "%N%"=="1" set "BOARD=zybo"
if "%N%"=="2" set "BOARD=z7-10"
if "%N%"=="3" set "BOARD=z7-20"
:have_board
if not exist "vivado\ps_%BOARD%.tcl" (
  echo Unknown board "%BOARD%".
  goto fail
)

if not exist "DOOM1.WAD" (
  echo DOOM1.WAD is missing. It is the free shareware game file, version 1.9.
  echo The README says where to get it. Put it next to doom.bat and start this again.
  goto fail
)

if defined MODE goto have_mode
echo.
echo  What do you want to do?
echo    1  Run once over USB. Nothing is stored, it is gone at power off.
echo    2  Save to the board's flash. Doom then starts at power on, without the PC.
echo    3  Make the files for a microSD card. Needs no SDK.
set "N="
set /p "N=Number [1]: "
set "MODE=run"
if "%N%"=="2" set "MODE=flash"
if "%N%"=="3" set "MODE=sd"
:have_mode

rem ---- find the tools: PATH first, then the usual install folders on each drive
call :find VIVADO vivado.bat Vivado
call :find XSDB xsdb.bat SDK Vitis Vivado
if not defined VIVADO (
  echo Vivado was not found. Run settings64.bat from the Vivado folder first, then start this again from that window.
  goto fail
)

rem ---- bitstream: built once, reused afterwards
if not exist "vivado\out_%BOARD%\doom.bit" (
  echo.
  echo Building the FPGA design. This happens once and can take 15 to 40 minutes.
  call "%VIVADO%" -mode batch -notrace -nojournal -log "vivado\build_%BOARD%.log" -source vivado\build.tcl -tclargs %BOARD%
)
if not exist "vivado\out_%BOARD%\doom.bit" (
  echo The build failed. See vivado\build_%BOARD%.log
  goto fail
)

if /i "%MODE%"=="sd" goto sd
if not defined XSDB (
  echo.
  echo The FPGA design is built, but the USB loader xsdb was not found. It is part of Xilinx SDK.
  echo Install it from Vivado: Help, Add Design Tools or Devices, tick Software Development Kit.
  echo Then start this again. Or choose option 3 to use a microSD card.
  goto fail
)
echo.
echo Set the boot jumper JP5 to JTAG, connect USB and HDMI, switch the board on.
pause
if /i "%MODE%"=="flash" (
  call "%XSDB%" vivado\flash.tcl %BOARD% DOOM1.WAD
) else (
  call "%XSDB%" vivado\run.tcl %BOARD% DOOM1.WAD
)
if errorlevel 1 goto fail
python -c "import tkinter" >nul 2>nul
if errorlevel 1 goto done
echo.
echo Opening the keyboard and mouse window. Click it to play.
start "Doom input" python tools\doom_keys.py
echo.
if "%~2"=="" pause
exit /b 0

:sd
call "%VIVADO%" -mode batch -notrace -nojournal -nolog -source vivado\image.tcl -tclargs %BOARD% DOOM1.WAD
if not exist "vivado\out_%BOARD%\sdcard\DOOM.IMG" goto fail
echo.
echo Copy the 3 files from  vivado\out_%BOARD%\sdcard  to an empty FAT32 microSD card.
echo Put it in the board, set the boot jumper JP5 to SD, connect HDMI, switch on.

:done
echo.
echo To play with this PC's keyboard and mouse, install Python 3 and run:  python tools\doom_keys.py
echo.
if "%~2"=="" pause
exit /b 0

:fail
echo.
if "%~2"=="" pause
exit /b 1

rem ---- :find VARIABLE program folder [folder...]
rem      looks on PATH, then in <drive>:\Xilinx\<folder>\<version> and the newer layout
:find
set "%~1="
for /f "delims=" %%P in ('where %~2 2^>nul') do if not defined %~1 set "%~1=%%P"
if defined %~1 exit /b 0
set "FVAR=%~1"
set "FEXE=%~2"
:find_next
if "%~3"=="" exit /b 0
set "SUB=%~3"
for %%D in (C D E F) do for %%R in (Xilinx AMDDesignTools) do call :probe "%%D:\%%R"
if defined %FVAR% exit /b 0
shift /3
goto find_next

:probe
for /f "delims=" %%V in ('dir /b /ad /on "%~1\%SUB%\20*" 2^>nul') do if exist "%~1\%SUB%\%%V\bin\%FEXE%" set "%FVAR%=%~1\%SUB%\%%V\bin\%FEXE%"
for /f "delims=" %%V in ('dir /b /ad /on "%~1\20*" 2^>nul') do if exist "%~1\%%V\%SUB%\bin\%FEXE%" set "%FVAR%=%~1\%%V\%SUB%\bin\%FEXE%"
exit /b 0
