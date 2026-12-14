; =====================================================================
; src/mm_bench.asm - randomized benchmark (L3)               [TASK M5-4]
; ---------------------------------------------------------------------
; bench_run(ECX = ops) per section 4.7:
;   - requires an empty heap (mm_leaks == 0)
;   - resets the LCG seed to 1234h (deterministic transcripts)
;   - workload per op: r = rand() mod 100
;       r < 45 or no live handle -> alloc(16 + rand mod 1008)
;       45 <= r < 85             -> free(random live handle)
;       else                     -> resize(random live, 16 + rand mod 1008)
;   - mm_check every 2000 ops; live set kept in blv[] (swap-remove)
;   - frees everything at the end so consecutive runs compare cleanly
;   - report: strategy/seed/ops, alloc ok/fail, free, resize (moved),
;     ms, rate = ops*1000/ms, peak, frag before/after, check errors
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

EXTERN  seed:DWORD
EXTERN  s_rand:PROC, s_ticks:PROC, s_conputs:PROC, s_condec:PROC, s_connl:PROC
EXTERN  mm_alloc:PROC, mm_free:PROC, mm_resize:PROC, mm_check:PROC
EXTERN  mm_leaks:PROC, mm_freeram:PROC, mm_largest:PROC
EXTERN  strategy:DWORD, s_peak:DWORD, s_moved:DWORD

PUBLIC  bench_run, bfrag

.DATA
blv             DD 256 DUP(?)       ; live handle list
blive           DD 0
baok            DD ?
bafail          DD ?
bfree           DD ?
bresize         DD ?
bt0             DD ?
bms             DD ?
bchk            DD ?
bchk2           DD 2000             ; ops until the next mm_check
bmoved0         DD ?
bfr0            DD ?
bfr1            DD ?
bn_s1           DB 'strategy='
bn_s1_len       EQU $ - bn_s1
bn_bd           DB 'BD'
bn_ff           DB 'FF'
bn_s2           DB ' seed=1234 ops='
bn_s2_len       EQU $ - bn_s2
bn_nl           DB 0Ah
bn_s3           DB 'alloc ok='
bn_s3_len       EQU $ - bn_s3
bn_s4           DB ' fail='
bn_s4_len       EQU $ - bn_s4
bn_s5           DB '  free='
bn_s5_len       EQU $ - bn_s5
bn_s6           DB '  resize='
bn_s6_len       EQU $ - bn_s6
bn_s7           DB ' (moved='
bn_s7_len       EQU $ - bn_s7
bn_s8           DB ')',0Ah,'ms='
bn_s8_len       EQU $ - bn_s8
bn_s9           DB '  rate='
bn_s9_len       EQU $ - bn_s9
bn_s10          DB ' ops/s   peak='
bn_s10_len      EQU $ - bn_s10
bn_s11          DB 0Ah,'frag before='
bn_s11_len      EQU $ - bn_s11
bn_s12          DB '%  after='
bn_s12_len      EQU $ - bn_s12
bn_s13          DB '%    check errors='
bn_s13_len      EQU $ - bn_s13
bn_s14          DB 0Ah
bn_s14_len      EQU $ - bn_s14
bn_empty        DB 'bench needs an empty heap',0Ah
bn_empty_len    EQU $ - bn_empty

.CODE
; ---------------------------------------------------------------------
; bfrag - fragmentation percentage: (free - largest) * 100 / free
; out: EAX = percent (0 when free == 0)
; clobbers: EAX, ECX, EDX, EBX
; ---------------------------------------------------------------------
bfrag PROC
    push    ebx
    call    mm_freeram
    mov     ebx, eax            ; free total
    call    mm_largest
    mov     ecx, eax            ; largest free block
    mov     eax, ebx
    sub     eax, ecx
    imul    eax, eax, 100
    test    ebx, ebx
    jz      bf_zero
    xor     edx, edx
    div     ebx
    pop     ebx
    ret
bf_zero:
    xor     eax, eax
    pop     ebx
    ret
bfrag ENDP

; ---------------------------------------------------------------------
; bench_run - run the deterministic workload and print the report
; in:  ECX = number of operations (>= 1)
; out: CF=0 ok (EAX = mm_check error total) / CF=1 + EAX = error
; clobbers: EAX, ECX, EDX, ESI, EDI, EBX, EBP
; ---------------------------------------------------------------------
bench_run PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    push    ecx                 ; ops (mm_leaks below clobbers ECX)
    ; requires an empty heap:
    call    mm_leaks
    test    eax, eax
    jz      br_go
    mov     eax, E_STRATBUSY
    add     esp, 4
    stc
    jmp     br_ret
br_go:
    mov     ebx, [esp]          ; reload ops
    test    ebx, ebx
    jz      br_xbad
    jmp     br_main
br_xbad:
    jmp     br_bad
br_main:
    mov     dword ptr seed, 1234h       ; deterministic workload
    call    bfrag
    mov     bfr0, eax
    mov     eax, s_moved
    mov     bmoved0, eax
    mov     dword ptr bchk, 0
    mov     dword ptr bchk2, 200    ; audit every 200 ops (500-op smoke = 2 audits)
    mov     dword ptr blive, 0
    mov     dword ptr baok, 0
    mov     dword ptr bafail, 0
    mov     dword ptr bfree, 0
    mov     dword ptr bresize, 0
    call    s_ticks
    mov     bt0, eax
    xor     ebp, ebp            ; i = 0
br_loop:
    cmp     ebp, ebx
    jae     br_xe
    call    s_rand
    xor     edx, edx
    mov     ecx, 100
    div     ecx                 ; EDX = r (0..99)
    cmp     dword ptr blive, 0
    je      br_xa
    cmp     edx, 45
    jb      br_xa
    cmp     edx, 85
    jb      br_xf
    call    b_doresize
    jmp     br_chk
br_xe:
    jmp     br_end              ; trampoline (short jumps cannot reach)
br_xa:
    call    b_doalloc
    jmp     br_chk
br_xf:
    call    b_dofree
    jmp     br_chk
br_chk:
    inc     ebp
    dec     dword ptr bchk2
    jnz     br_xl
    mov     dword ptr bchk2, 2000
    call    mm_check            ; periodic full audit
    add     bchk, eax
    jmp     br_loop
br_xl:
    jmp     br_loop
br_end:
    call    s_ticks
    mov     ecx, eax
    sub     ecx, bt0            ; elapsed milliseconds
    jnz     br_m1
    inc     ecx                 ; avoid div by zero on fast runs
br_m1:
    mov     bms, ecx
    call    bfrag               ; "after" = fragmentation the workload
    mov     bfr1, eax           ;   created, BEFORE the cleanup below
    ; free every live handle so consecutive runs start clean:
br_fl:
    cmp     dword ptr blive, 0
    je      br_fd
    mov     ecx, blive
    dec     ecx
    push    ecx
    mov     ebx, [blv+ecx*4]
    call    mm_free
    pop     ecx
    mov     blive, ecx
    jmp     br_fl
br_fd:
    ; ---- report (fixed format, section 4.7) ----
    mov     esi, OFFSET bn_s1
    mov     ecx, bn_s1_len
    call    s_conputs
    mov     eax, strategy
    cmp     eax, STRAT_FF
    je      br_ff
    mov     esi, OFFSET bn_bd
    jmp     br_s1
br_ff:
    mov     esi, OFFSET bn_ff
br_s1:
    mov     ecx, 2
    call    s_conputs
    mov     esi, OFFSET bn_s2
    mov     ecx, bn_s2_len
    call    s_conputs
    mov     eax, [esp]          ; ops (br_fl above clobbered EBX)
    call    s_condec
    mov     esi, OFFSET bn_nl
    mov     ecx, 1
    call    s_conputs
    mov     esi, OFFSET bn_s3
    mov     ecx, bn_s3_len
    call    s_conputs
    mov     eax, baok
    call    s_condec
    mov     esi, OFFSET bn_s4
    mov     ecx, bn_s4_len
    call    s_conputs
    mov     eax, bafail
    call    s_condec
    mov     esi, OFFSET bn_s5
    mov     ecx, bn_s5_len
    call    s_conputs
    mov     eax, bfree
    call    s_condec
    mov     esi, OFFSET bn_s6
    mov     ecx, bn_s6_len
    call    s_conputs
    mov     eax, bresize
    call    s_condec
    mov     esi, OFFSET bn_s7
    mov     ecx, bn_s7_len
    call    s_conputs
    mov     eax, s_moved
    sub     eax, bmoved0
    call    s_condec
    mov     esi, OFFSET bn_s8
    mov     ecx, bn_s8_len
    call    s_conputs
    mov     eax, bms
    call    s_condec
    mov     esi, OFFSET bn_s9
    mov     ecx, bn_s9_len
    call    s_conputs
    mov     eax, [esp]          ; ops
    imul    eax, eax, 1000
    xor     edx, edx
    div     dword ptr bms       ; rate = ops * 1000 / ms
    call    s_condec
    mov     esi, OFFSET bn_s10
    mov     ecx, bn_s10_len
    call    s_conputs
    mov     eax, s_peak
    call    s_condec
    mov     esi, OFFSET bn_s11
    mov     ecx, bn_s11_len
    call    s_conputs
    mov     eax, bfr0
    call    s_condec
    mov     esi, OFFSET bn_s12
    mov     ecx, bn_s12_len
    call    s_conputs
    mov     eax, bfr1
    call    s_condec
    mov     esi, OFFSET bn_s13
    mov     ecx, bn_s13_len
    call    s_conputs
    mov     eax, bchk
    call    s_condec
    mov     esi, OFFSET bn_s14
    mov     ecx, bn_s14_len
    call    s_conputs
    mov     eax, bchk
    add     esp, 4              ; discard the saved-ops slot
    clc
br_ret:
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret
br_bad:
    mov     eax, E_BADSIZE
    add     esp, 4
    stc
    jmp     br_ret
bench_run ENDP

; ---------------------------------------------------------------------
; b_doresize - resize a random live handle (called from the loop)
; clobbers: EAX, ECX, EDX, ESI ; preserves EBX (ops)
; ---------------------------------------------------------------------
b_doresize PROC
    push    ebx                 ; ops (mm_resize preserves EBX)
    call    s_rand
    xor     edx, edx
    div     dword ptr blive     ; EDX = live index
    mov     esi, [blv+edx*4]    ; handle
    mov     ebx, esi
    call    s_rand
    xor     edx, edx
    mov     ecx, 1008
    div     ecx
    lea     ecx, [edx+16]       ; new size = 16 + rand mod 1008
    call    mm_resize
    pop     ebx
    inc     bresize
    ret
b_doresize ENDP

; ---------------------------------------------------------------------
; b_doalloc - alloc with a random size, append to the live list
; clobbers: EAX, ECX, EDX ; preserves EBX (ops)
; ---------------------------------------------------------------------
b_doalloc PROC
    push    ebx
    call    s_rand
    xor     edx, edx
    mov     ecx, 1008
    div     ecx
    lea     ecx, [edx+16]       ; size = 16 + rand mod 1008
    call    mm_alloc
    pop     ebx
    jnc     bda1
    inc     bafail
    ret
bda1:
    inc     baok
    mov     edx, blive
    mov     [blv+edx*4], eax    ; append to the live list
    inc     blive
    ret
b_doalloc ENDP

; ---------------------------------------------------------------------
; b_dofree - free a random live handle, swap-remove from the list
; clobbers: EAX, ECX, EDX ; preserves EBX (ops)
; ---------------------------------------------------------------------
b_dofree PROC
    push    ebx                 ; ops
    call    s_rand
    xor     edx, edx
    div     dword ptr blive     ; EDX = live index (the dispatcher's EDX is
    push    edx                 ;   the op selector r, NOT an index!)
    mov     ebx, [blv+edx*4]
    call    mm_free
    pop     edx
    pop     ebx
    jnc     bdf1
    ret                     ; failed free: keep the handle live
bdf1:
    inc     bfree
    mov     ecx, blive
    dec     ecx
    mov     eax, [blv+ecx*4]
    mov     [blv+edx*4], eax
    mov     blive, ecx
    ret
b_dofree ENDP

        END
