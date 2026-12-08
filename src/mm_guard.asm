; =====================================================================
; src/mm_guard.asm - guard layer (M1 subset)                  [TASK M1/M3]
; ---------------------------------------------------------------------
; M1 scope: g_verify (magic + tail canary check used by mm_free) and a
; minimal mm_check full-pool audit (error count only).
; M3 will add: chk_log/chk_map reporting, mm_leaks, stats printing and
; the remaining s_* counter wiring.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  g_verify, mm_check, bm_alloc, bm_free
PUBLIC  s_alloc, s_free, s_fail, s_corrupt, s_moved, s_use, s_peak, s_req
EXTERN  pool_base:DWORD, handles:BYTE
EXTERN  bit_test:PROC, bit_set:PROC, bit_clr:PROC

.DATA
bm_alloc        DB 8192 DUP(?)      ; 1 bit per granule: allocated block start
bm_free         DB 139264 DUP(?)    ; 17 orders x 8192 bytes: free block starts
chk_map         DB 8192 DUP(?)      ; (M3) corrupt granule map for the view
chk_log         DB 96 DUP(?)        ; (M3) 8 entries x 12 bytes
leak_buf        DB 128 DUP(?)       ; (M3) 16 entries x 8 bytes
s_alloc         DD ?
s_free          DD ?
s_fail          DD ?
s_corrupt        DD ?
s_moved         DD ?
s_use           DD ?
s_peak          DD ?
s_req           DD ?

.CODE
; ---------------------------------------------------------------------
; g_verify - verify an allocated block's magic and tail canary
; in:  EDX = block offset, ECX = requested size
; out: CF=1 corrupted / CF=0 ok
; clobbers: EAX, EBX
; ---------------------------------------------------------------------
g_verify PROC
    mov     eax, pool_base
    lea     ebx, [eax+edx]      ; block VA
    cmp     dword ptr [ebx], MAGIC_ALLOC
    jne     gv_bad
    lea     eax, [ebx+ecx+8]    ; tail VA (payload starts at +8)
    cmp     dword ptr [eax], MAGIC_TAIL
    jne     gv_bad
    clc
    ret
gv_bad:
    mov     eax, E_CORRUPT
    stc
    ret
g_verify ENDP

; ---------------------------------------------------------------------
; mm_check - full-pool integrity audit (M1 minimal: count errors)
; checks per allocated granule: magic, handle backref, entry status,
; entry.off == block, tail canary
; out: EAX = error count
; clobbers: EAX, ECX, EDX, ESI, EDI, EBX
; ---------------------------------------------------------------------
mm_check PROC
    push    ebx
    push    esi
    push    edi
    xor     edi, edi            ; error count
    xor     esi, esi            ; g = 0
mc_loop:
    cmp     esi, POOL_GRAN
    jae     mc_done
    mov     eax, OFFSET bm_alloc
    mov     edx, esi
    call    bit_test
    test    al, al
    jz      mc_next
    ; allocated block start at b = g*16:
    mov     eax, pool_base
    mov     edx, esi
    shl     edx, 4
    lea     ebx, [eax+edx]      ; block VA (EDX = b kept)
    cmp     dword ptr [ebx], MAGIC_ALLOC
    je      mc_h
    inc     edi
    jmp     mc_next
mc_h:
    mov     eax, [ebx+4]        ; handle backref
    cmp     eax, MAX_HANDLES
    jae     mc_bad
    mov     ecx, eax
    shl     ecx, 4
    add     ecx, OFFSET handles ; entry VA
    cmp     byte ptr [ecx+H_STATUS], 1
    jne     mc_bad
    cmp     [ecx+H_OFF], edx    ; entry.off == block offset?
    jne     mc_bad
    mov     eax, [ecx+H_SIZE]
    lea     eax, [ebx+eax+8]    ; tail VA
    cmp     dword ptr [eax], MAGIC_TAIL
    je      mc_next
mc_bad:
    inc     edi
mc_next:
    inc     esi
    jmp     mc_loop
mc_done:
    mov     eax, edi
    pop     edi
    pop     esi
    pop     ebx
    ret
mm_check ENDP

        END
