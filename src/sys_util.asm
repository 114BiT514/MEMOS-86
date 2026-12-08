; =====================================================================
; src/sys_util.asm - platform layer (M1 subset)              [TASK M1/M4]
; ---------------------------------------------------------------------
; M1 scope: s_poolalloc (used by mm_init) and s_rand (used by the M1
; test driver). M4-1 completes the full function set of section 5.1.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  s_poolalloc, s_rand, seed

.DATA
seed            DD 1234h             ; fixed LCG seed (deterministic)

.CODE
; ---------------------------------------------------------------------
; s_poolalloc - allocate the 1MB pool via VirtualAlloc
; out: EAX = base address (NULL = failure)
; clobbers: EAX, ECX, EDX (stdcall)
; ---------------------------------------------------------------------
s_poolalloc PROC
    invoke  VirtualAlloc, NULL, POOL_BYTES, MEM_COMMIT OR MEM_RESERVE, PAGE_READWRITE
    ret
s_poolalloc ENDP

; ---------------------------------------------------------------------
; s_rand - 32-bit LCG: seed = seed*1103515245 + 12345
; out: EAX = random value
; clobbers: EAX
; ---------------------------------------------------------------------
s_rand PROC
    imul    eax, seed, 1103515245
    add     eax, 12345
    mov     seed, eax
    ret
s_rand ENDP

        END
