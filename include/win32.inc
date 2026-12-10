; ============ WIN32.INC - minimal Win32 API surface for MEMOS-86 ============
; Self-contained: no SDK headers / masm32 includes required.
; Link with kernel32.lib (VS LIB env or /LIBPATH, see tools\build.bat).
; Plain text I/O uses WriteFile/ReadFile (work on console handles AND
; when std streams are redirected). Color/cursor APIs are console-only.

; ---- constants ----
NULL                 EQU 0
STD_OUTPUT_HANDLE    EQU -11          ; GetStdHandle id
STD_INPUT_HANDLE     EQU -10
MEM_COMMIT           EQU 1000h
MEM_RESERVE          EQU 2000h
MEM_RELEASE          EQU 8000h
PAGE_READWRITE       EQU 4

; ---- kernel32 prototypes (stdcall; call via INVOKE only) ----
GetStdHandle                PROTO STDCALL :DWORD
WriteFile                   PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
ReadFile                    PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
GetCommandLineA             PROTO STDCALL
GetConsoleMode              PROTO STDCALL :DWORD,:DWORD
GetConsoleScreenBufferInfo  PROTO STDCALL :DWORD,:DWORD
ScrollConsoleScreenBufferA  PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
WriteConsoleOutputA         PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
SetConsoleTextAttribute     PROTO STDCALL :DWORD,:DWORD
SetConsoleCursorPosition    PROTO STDCALL :DWORD,:DWORD
GetConsoleCursorInfo        PROTO STDCALL :DWORD,:DWORD
SetConsoleCursorInfo        PROTO STDCALL :DWORD,:DWORD
FillConsoleOutputCharacterA PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
FillConsoleOutputAttribute  PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
SetConsoleTitleA            PROTO STDCALL :DWORD
VirtualAlloc                PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD
VirtualFree                 PROTO STDCALL :DWORD,:DWORD,:DWORD
GetTickCount                PROTO STDCALL
Sleep                       PROTO STDCALL :DWORD
ExitProcess                 PROTO STDCALL :DWORD

includelib kernel32.lib
