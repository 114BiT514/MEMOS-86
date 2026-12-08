; =====================================================================
; MEMOS-86 - src/main.asm - M0 bootstrap (IA-32 / Win32 console) [TASK M0-1]
; ---------------------------------------------------------------------
; EXE entry point. M0 scope:
;   1. get console handles (GetStdHandle)
;   2. allocate the 1MB pool via VirtualAlloc (INVOKE, stdcall)
;   3. print "MEMOS-86 bootstrap OK" and the pool base address in hex
;      (plain text via WriteFile - works on console and when redirected)
;   4. exit 0 via ExitProcess
; On VirtualAlloc failure: print the E_DOSMEM message and exit with
; code E_DOSMEM (9).
; NOTE: .DATA precedes .CODE by convention - INVOKE is a macro expanded
; on pass 1, so symbols it references must already be defined.
; Printing is done directly here for M0 only; from M4 all console output
; goes through sys_util.asm (s_print, also WriteFile). Kernel calls in
; the entry module are allowed (ARCHITECTURE.md section 7, rule 6).
; =====================================================================
        .386
        .MODEL  FLAT, STDCALL
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

.DATA
hstdout         DD ?
written         DD ?
msg_ok          DB 'MEMOS-86 bootstrap OK',0Dh,0Ah
                DB 'pool base = 0x'
hexbuf          DB 8 DUP('0')
                DB 0Dh,0Ah
msg_ok_len      EQU $ - msg_ok
msg_dosmem      DB 'MEMOS-86 bootstrap FAILED: E_DOSMEM (VirtualAlloc failed)',0Dh,0Ah
msg_dosmem_len  EQU $ - msg_dosmem

.CODE
; plain label (not PROC) - a STDCALL PROC would decorate the entry symbol
; to start@0 and clash with the command-line /ENTRY:start (LNK4258).
start:
        ; ---- console handles -----------------------------------------
        invoke  GetStdHandle, STD_OUTPUT_HANDLE
        mov     hstdout, eax

        ; ---- allocate the 1MB pool (VirtualAlloc) --------------------
        invoke  VirtualAlloc, NULL, POOL_BYTES, MEM_COMMIT OR MEM_RESERVE, PAGE_READWRITE
        test    eax, eax
        jz      dosmem_fail

        ; ---- format pool base as 8 hex digits into hexbuf ------------
        mov     edx, eax                ; EDX = pool base
        mov     edi, OFFSET hexbuf
        add     edi, 7                  ; write low nibble first (right to left)
        mov     ecx, 8                  ; 8 hex digits
hex_digit:
        mov     eax, edx
        and     al, 0Fh                 ; current nibble
        add     al, '0'
        cmp     al, '9'
        jbe     hex_store
        add     al, 7                   ; 0Ah..0Fh -> 'A'..'F'
hex_store:
        mov     [edi], al
        dec     edi
        shr     edx, 4                  ; next nibble (386+: immediate count)
        loop    hex_digit

        ; ---- print success banner, exit 0 -----------------------------
        invoke  WriteFile, hstdout, OFFSET msg_ok, msg_ok_len, OFFSET written, NULL
        invoke  ExitProcess, 0

dosmem_fail:
        invoke  WriteFile, hstdout, OFFSET msg_dosmem, msg_dosmem_len, OFFSET written, NULL
        invoke  ExitProcess, E_DOSMEM   ; exit code 9

.STACK 4096

        END start
