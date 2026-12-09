; =====================================================================
; src/mm_guard.asm - guard layer (M3)                         [TASK M1/M3]
; ---------------------------------------------------------------------
; g_verify (magic + tail canary check used by the mm_free path),
; mm_check full-pool audit with kind-coded chk_log + chk_map (M3),
; mm_leaks live-handle listing (M3). The s_* counters are wired in the
; mm_* total-control functions; the UI reads them via EXTRN.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  g_verify, mm_check, mm_leaks, bm_alloc, bm_free
PUBLIC  chk_map, chk_log, leak_buf
PUBLIC  s_alloc, s_free, s_fail, s_corrupt, s_moved, s_use, s_peak, s_req
EXTERN  pool_base:DWORD, handles:BYTE
EXTERN  bit_test:PROC, bit_set:PROC, bit_clr:PROC

.DATA
bm_alloc        DB 8192 DUP(?)      ; 1 bit per granule: allocated block start
bm_free         DB 139264 DUP(?)    ; 17 orders x 8192 bytes: free block starts
chk_map         DB 8192 DUP(?)      ; (M3) corrupt granule map for the view
chk_log         DB 96 DUP(?)        ; 8 entries x 12 bytes: off dd, h dd, kind dd
leak_buf        DB 128 DUP(?)       ; 16 entries x 8 bytes: h dd, size dd
chk_used        DD ?                ; chk_log entries written by the last mm_check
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
; mm_check - full-pool integrity audit
; forward pass (per bm_alloc granule): magic (kind 1), handle backref /
;   entry.status / entry.off == block (kind 3), tail canary (kind 2)
; reverse pass (per status==1 handle): bm_alloc bit must be set (kind 4)
; first 8 errors -> chk_log (off/h/kind dd), corrupt granules -> chk_map
; (chk_map is cleared at the start of every audit)
; out: EAX = error count
; clobbers: EAX, ECX, EDX, ESI, EDI, EBX
; ---------------------------------------------------------------------
mm_check PROC
    push    ebx
    push    esi
    push    edi
    mov     chk_used, 0
    mov     edi, OFFSET chk_map
    mov     ecx, 8192/4
    xor     eax, eax
    cld
    rep     stosd               ; clear chk_map
    xor     edi, edi            ; error count
    xor     esi, esi            ; g = 0
mc_loop:
    cmp     esi, POOL_GRAN
    jae     mc_rev
    mov     eax, OFFSET bm_alloc
    mov     edx, esi
    call    bit_test
    test    al, al
    jz      mc_next
    ; allocated block start at b = g*16:
    mov     edx, esi
    shl     edx, 4              ; EDX = b
    mov     eax, pool_base
    lea     ebx, [eax+edx]      ; block VA
    cmp     dword ptr [ebx], MAGIC_ALLOC
    je      mc_h
    mov     eax, [ebx+4]        ; backref as read
    mov     ecx, 1              ; kind 1 = bad magic
    call    mc_log
    jmp     mc_next
mc_h:
    mov     eax, [ebx+4]        ; handle backref
    cmp     eax, MAX_HANDLES
    jae     mc_hbad
    mov     ecx, eax
    shl     ecx, 4
    add     ecx, OFFSET handles ; entry VA
    cmp     byte ptr [ecx+H_STATUS], 1
    jne     mc_hbad
    cmp     [ecx+H_OFF], edx    ; entry.off == block offset?
    jne     mc_hbad
    mov     eax, [ecx+H_SIZE]
    lea     eax, [ebx+eax+8]    ; tail VA
    cmp     dword ptr [eax], MAGIC_TAIL
    je      mc_next
    mov     ecx, 2              ; kind 2 = tail canary
    mov     eax, [ebx+4]        ; handle
    call    mc_log
    jmp     mc_next
mc_hbad:
    mov     eax, [ebx+4]        ; handle as read
    mov     ecx, 3              ; kind 3 = handle/backref mismatch
    call    mc_log
    jmp     mc_next
mc_next:
    inc     esi
    jmp     mc_loop

    ; reverse pass: every live handle needs its bm_alloc bit
mc_rev:
    xor     esi, esi            ; h = 0
mc_rloop:
    cmp     esi, MAX_HANDLES
    jae     mc_done
    mov     ecx, esi
    shl     ecx, 4
    mov     eax, OFFSET handles
    cmp     byte ptr [eax+ecx+H_STATUS], 1
    jne     mc_rnext
    mov     edx, [eax+ecx+H_OFF]    ; block offset
    cmp     edx, POOL_BYTES
    jae     mc_rbad                 ; out-of-range off: log, skip map bit
    push    edx
    shr     edx, 4
    mov     eax, OFFSET bm_alloc
    call    bit_test
    pop     edx
    test    al, al
    jnz     mc_rnext            ; bit set: consistent
mc_rbad:
    mov     eax, esi            ; handle
    mov     ecx, 4              ; kind 4 = bitmap inconsistency
    call    mc_log
mc_rnext:
    inc     esi
    jmp     mc_rloop
mc_done:
    mov     eax, edi
    pop     edi
    pop     esi
    pop     ebx
    ret

; mc_log - record one audit error (near helper of mm_check)
; in:  EAX = handle value, ECX = kind (1..4), EDX = block offset
; out: EDI (caller's error count) incremented
; clobbers: EAX, ECX, EDX, EBX
mc_log:
    push    eax                 ; handle    [esp+8]
    push    ecx                 ; kind      [esp+4]
    push    edx                 ; off       [esp+0]
    inc     edi
    mov     eax, [esp]          ; off
    cmp     eax, POOL_BYTES
    jae     mc_l_nomap          ; out of range: skip the map bit
    shr     eax, 4
    mov     edx, eax
    mov     eax, OFFSET chk_map
    call    bit_set
mc_l_nomap:
    mov     ebx, chk_used
    cmp     ebx, 8
    jae     mc_l_pop
    imul    ebx, ebx, 12
    add     ebx, OFFSET chk_log
    mov     eax, [esp]          ; off
    mov     [ebx], eax
    mov     eax, [esp+8]        ; handle
    mov     [ebx+4], eax
    mov     eax, [esp+4]        ; kind
    mov     [ebx+8], eax
    inc     chk_used
mc_l_pop:
    pop     edx
    pop     ecx
    pop     eax
    ret
mm_check ENDP

; ---------------------------------------------------------------------
; mm_leaks - scan the handle table for live (allocated) handles
; out: EAX = live count; leak_buf holds the first 16 (h dd, size dd)
; clobbers: EAX, ECX, EDX, ESI, EDI (EBX preserved)
; ---------------------------------------------------------------------
mm_leaks PROC
    push    ebx
    push    esi
    push    edi
    xor     esi, esi            ; h = 0
    xor     edi, edi            ; count
ml_scan:
    cmp     esi, MAX_HANDLES
    jae     ml_done
    mov     ecx, esi
    shl     ecx, 4
    mov     eax, OFFSET handles
    cmp     byte ptr [eax+ecx+H_STATUS], 1
    jne     ml_next
    inc     edi
    cmp     edi, 16
    ja      ml_next             ; record only the first 16
    mov     edx, edi
    dec     edx                 ; idx
    imul    edx, edx, 8
    add     edx, OFFSET leak_buf
    mov     [edx], esi          ; h
    mov     eax, [eax+ecx+H_SIZE]
    mov     [edx+4], eax        ; requested size
ml_next:
    inc     esi
    jmp     ml_scan
ml_done:
    mov     eax, edi
    pop     edi
    pop     esi
    pop     ebx
    ret
mm_leaks ENDP

        END
