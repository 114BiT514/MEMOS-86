@echo off
rem ============================================================
rem MEMOS-86 build script (IA-32)                  [TASK M0-1 rev3]
rem Run from the project root in any Windows command prompt.
rem Toolchain auto-detection:
rem   1. if ml.exe is already in PATH, use it
rem   2. else locate Visual Studio via vswhere.exe and call
rem      vcvars32.bat (fallbacks: vcvarsall.bat x86,
rem      VsDevCmd.bat -arch=x86) to initialize the x86 toolchain
rem   3. MASM32 SDK users: set PATH/LIBEXTRA in the config block
rem CAUTION: never set env vars named ML or LINK in this script -
rem ml.exe/link.exe read those env vars as extra command-line
rem arguments (that is why rev2 failed with A1000 "open file: ml").
rem ============================================================

rem ---- config -------------------------------------------------
set "LIBS=kernel32.lib"
set "LIBEXTRA="
rem set "PATH=%PATH%;C:\masm32\bin"
rem set "LIBEXTRA=/LIBPATH:C:\masm32\lib"
rem --------------------------------------------------------------

where ml >nul 2>nul && goto :ml_ok

rem ---- locate Visual Studio via vswhere ------------------------
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" goto :novs
set "VSPATH="
for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSPATH=%%i"
if "%VSPATH%"=="" goto :novs

set "PROJDIR=%CD%"

if exist "%VSPATH%\VC\Auxiliary\Build\vcvars32.bat" (
  echo [build] initializing x86 toolchain: vcvars32.bat
  call "%VSPATH%\VC\Auxiliary\Build\vcvars32.bat" >nul
  goto :check_ml
)
if exist "%VSPATH%\VC\Auxiliary\Build\vcvarsall.bat" (
  echo [build] initializing x86 toolchain: vcvarsall.bat x86
  call "%VSPATH%\VC\Auxiliary\Build\vcvarsall.bat" x86 >nul
  goto :check_ml
)
if exist "%VSPATH%\Common7\Tools\VsDevCmd.bat" (
  echo [build] initializing x86 toolchain: VsDevCmd.bat -arch=x86
  call "%VSPATH%\Common7\Tools\VsDevCmd.bat" -arch=x86 >nul
  goto :check_ml
)
goto :novs

:check_ml
cd /d "%PROJDIR%"
where ml >nul 2>nul || (echo ERROR: ml.exe still not found after VS init & goto :eof)

:ml_ok
rem ml 6+ searches INCLUDE files ONLY in /I dirs and the INCLUDE env var
rem (not the CWD, not the source dir) - give it both, belt and braces:
set "INCLUDE=include;%INCLUDE%"
if not exist build mkdir build
set "OBJS="

rem ---- assemble existing modules (entry module first) ----
if exist src\main.asm        ml /c /coff /I include src\main.asm
if exist src\mm_core.asm     ml /c /coff /I include src\mm_core.asm
if exist src\mm_handle.asm   ml /c /coff /I include src\mm_handle.asm
if exist src\mm_guard.asm    ml /c /coff /I include src\mm_guard.asm
if exist src\strategy_ff.asm ml /c /coff /I include src\strategy_ff.asm
if exist src\mm_bench.asm    ml /c /coff /I include src\mm_bench.asm
if exist src\sys_util.asm    ml /c /coff /I include src\sys_util.asm
if exist src\ui_shell.asm    ml /c /coff /I include src\ui_shell.asm
if exist src\ui_view.asm     ml /c /coff /I include src\ui_view.asm

rem ---- collect objects (ml default output = CWD, move into build\) ----
if exist main.obj        move /Y main.obj build\ >nul
if exist mm_core.obj     move /Y mm_core.obj build\ >nul
if exist mm_handle.obj   move /Y mm_handle.obj build\ >nul
if exist mm_guard.obj    move /Y mm_guard.obj build\ >nul
if exist strategy_ff.obj move /Y strategy_ff.obj build\ >nul
if exist mm_bench.obj    move /Y mm_bench.obj build\ >nul
if exist sys_util.obj    move /Y sys_util.obj build\ >nul
if exist ui_shell.obj    move /Y ui_shell.obj build\ >nul
if exist ui_view.obj     move /Y ui_view.obj build\ >nul

if exist build\main.obj        set "OBJS=build\main.obj"
if exist build\mm_core.obj     set "OBJS=%OBJS% build\mm_core.obj"
if exist build\mm_handle.obj   set "OBJS=%OBJS% build\mm_handle.obj"
if exist build\mm_guard.obj    set "OBJS=%OBJS% build\mm_guard.obj"
if exist build\strategy_ff.obj set "OBJS=%OBJS% build\strategy_ff.obj"
if exist build\mm_bench.obj    set "OBJS=%OBJS% build\mm_bench.obj"
if exist build\sys_util.obj    set "OBJS=%OBJS% build\sys_util.obj"
if exist build\ui_shell.obj    set "OBJS=%OBJS% build\ui_shell.obj"
if exist build\ui_view.obj     set "OBJS=%OBJS% build\ui_view.obj"

if "%OBJS%"=="" (
  echo ERROR: no source modules found in src\
  goto :eof
)

link /nologo /SUBSYSTEM:CONSOLE /ENTRY:start /OUT:memos.exe %OBJS% %LIBS% %LIBEXTRA%

if exist memos.exe (
  echo BUILD OK: memos.exe
) else (
  echo BUILD FAILED: memos.exe was not produced - see errors above.
)
goto :eof

:novs
echo ERROR: Visual Studio C++ x86 toolchain not found.
echo   - ml.exe not in PATH, and vswhere found no VS with the
echo     Microsoft.VisualStudio.Component.VC.Tools.x86.x64 component.
echo   - install the "Desktop development with C++" workload, or
echo     use MASM32 SDK and set PATH/LIBEXTRA in the config block.
