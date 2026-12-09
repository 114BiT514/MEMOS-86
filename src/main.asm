; =====================================================================
; MEMOS-86 - src/main.asm - M1+M2 test driver (temporary)  [TASK M1-2/M2]
; ---------------------------------------------------------------------
; Replaces the M0 bootstrap with the M1+M2 acceptance transcripts per
; ARCHITECTURE.md section 8:
;   T1: alloc 1024 x3            -> h=0/1/2, off=0/2048/4096
;   T2: free h=1; alloc 512      -> new block at off=2048 (split reuse)
;   T2L: M2 handle/lock subtests 1-13 (t2l_fail reports each failure)
;   T3: free all                 -> largest=freeram=1MB, head16=0, bit set
;   T4: 1000 random alloc/free   -> counters printed, audit clean
;   T5: free all, final audit    -> mm_check == 0
; Exit code 0 = all assertions passed, 1 = failures.
; Printing helpers here are temporary (replaced by ui_* at M4).
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

EXTERN  mm_init:PROC, mm_alloc:PROC, mm_free:PROC, mm_largest:PROC
EXTERN  mm_lock:PROC, mm_unlock:PROC
EXTERN  mm_freeram:PROC, mm_check:PROC, s_rand:PROC
EXTERN  handles:BYTE, free_head:DWORD, bm_free:BYTE, pool_base:DWORD
PUBLIC  hstdout, written

.DATA
hstdout         DD ?
written         DD ?
err_count       DD 0
t4_aok          DD 0
t4_afail        DD 0
t4_freed        DD 0
t2l_h           DD ?                ; handle under test (T2L subtests 3-7)
live_cnt        DD 0
lv              DD 256 DUP(?)       ; live handle list (test driver only)
hexbuf          DB 8 DUP('0')
decbuf          DB 12 DUP(?)

msg_crlf        DB 0Dh, 0Ah
msg_0x          DB '0x'
msg_banner      DB 'MEMOS-86 M1+M2 test driver', 0Dh, 0Ah
msg_banner_len  EQU $ - msg_banner
msg_t1          DB '[T1] alloc 1024 -> h='
msg_t1_len      EQU $ - msg_t1
msg_off         DB ' off='
msg_off_len     EQU $ - msg_off
msg_t2free      DB '[T2] free h='
msg_t2free_len  EQU $ - msg_t2free
msg_t2a         DB '[T2] alloc 512 -> h='
msg_t2a_len     EQU $ - msg_t2a
msg_t3free      DB '[T3] free all', 0Dh, 0Ah
msg_t3free_len  EQU $ - msg_t3free
msg_larg        DB '[T3] largest='
msg_larg_len    EQU $ - msg_larg
msg_free        DB ' freeram='
msg_free_len    EQU $ - msg_free
msg_t4          DB '[T4] random 1000 rounds: alloc_ok='
msg_t4_len      EQU $ - msg_t4
msg_t4b         DB ' alloc_fail='
msg_t4b_len     EQU $ - msg_t4b
msg_t4c         DB ' freed='
msg_t4c_len     EQU $ - msg_t4c
msg_t4chk       DB '[T4] check_errors='
msg_t4chk_len   EQU $ - msg_t4chk
msg_t5          DB '[T5] after free-all: largest='
msg_t5_len      EQU $ - msg_t5
msg_chk         DB ' check_errors='
msg_chk_len     EQU $ - msg_chk
msg_pass        DB 'MEMOS-86 RESULT: PASS', 0Dh, 0Ah
msg_pass_len    EQU $ - msg_pass
msg_fail        DB 'MEMOS-86 RESULT: FAIL errors='
msg_fail_len    EQU $ - msg_fail
msg_t2l         DB '[T2L] M2 handle/lock tests', 0Dh, 0Ah
msg_t2l_len     EQU $ - msg_t2l
msg_mmifail     DB 'mm_init FAILED', 0Dh, 0Ah
msg_mmifail_len EQU $ - msg_mmifail
msg_afail       DB ' ALLOC-FAIL'
msg_afail_len   EQU $ - msg_afail
msg_offmis      DB ' OFF-MISMATCH'
msg_offmis_len  EQU $ - msg_offmis
msg_t2lf        DB '[T2L] subtest '
msg_t2lf_len    EQU $ - msg_t2lf
msg_exp         DB ' exp='
msg_exp_len     EQU $ - msg_exp
msg_got         DB ' got='
msg_got_len     EQU $ - msg_got

.CODE
; ---------------------------------------------------------------------
; puts - print a buffer via WriteFile (works redirected too)
; in: ESI = ptr, ECX = length ; preserves EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
puts PROC
    push    esi
    push    ecx
    invoke  WriteFile, hstdout, esi, ecx, OFFSET written, NULL
    pop     ecx
    pop     esi
    ret
puts ENDP

; ---------------------------------------------------------------------
; p_crlf - print newline ; preserves all but EAX
; ---------------------------------------------------------------------
p_crlf PROC
    mov     esi, OFFSET msg_crlf
    mov     ecx, 2
    call    puts
    ret
p_crlf ENDP

; ---------------------------------------------------------------------
; p_dec - print EAX as decimal ; preserves EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
p_dec PROC
    push    ebx
    push    esi
    push    edi
    mov     ecx, 10
    mov     edi, OFFSET decbuf + 11
pd_loop:
    xor     edx, edx
    div     ecx
    add     dl, '0'
    mov     [edi], dl
    dec     edi
    test    eax, eax
    jnz     pd_loop
    inc     edi
    mov     ecx, OFFSET decbuf + 12
    sub     ecx, edi          ; length
    mov     esi, edi
    call    puts
    pop     edi
    pop     esi
    pop     ebx
    ret
p_dec ENDP

; ---------------------------------------------------------------------
; p_hex - print EAX as 0x + 8 hex digits ; preserves EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
p_hex PROC
    push    esi
    push    edi
    mov     edx, eax
    mov     edi, OFFSET hexbuf + 7
    mov     ecx, 8
ph_loop:
    mov     eax, edx
    and     al, 0Fh
    add     al, '0'
    cmp     al, '9'
    jbe     ph_store
    add     al, 7
ph_store:
    mov     [edi], al
    dec     edi
    shr     edx, 4
    loop    ph_loop
    mov     esi, OFFSET msg_0x
    mov     ecx, 2
    call    puts
    mov     esi, OFFSET hexbuf
    mov     ecx, 8
    call    puts
    pop     edi
    pop     esi
    ret
p_hex ENDP

; ---------------------------------------------------------------------
; get_off - EAX = handle -> EAX = block offset ; clobbers EAX, ECX, EDX
; ---------------------------------------------------------------------
get_off PROC
    mov     ecx, eax
    shl     ecx, 4
    mov     edx, OFFSET handles
    mov     eax, [edx+ecx+H_OFF]
    ret
get_off ENDP

; ---------------------------------------------------------------------
; t4_freeone - free one random live handle (swap-remove from lv)
; caller guarantees live_cnt > 0
; ---------------------------------------------------------------------
t4_freeone PROC
    mov     ecx, live_cnt
    call    s_rand
    xor     edx, edx
    div     ecx               ; EDX = random index
    push    edx               ; idx
    mov     ebx, OFFSET lv
    mov     ebx, [ebx+edx*4]  ; h
    call    mm_free
    jnc     tfo1
    call    p_hex               ; EAX = error code
    inc     err_count
tfo1:
    inc     t4_freed
    mov     edx, [esp]        ; idx
    mov     ecx, live_cnt
    dec     ecx
    mov     ebx, OFFSET lv
    mov     eax, [ebx+ecx*4]  ; last handle
    mov     [ebx+edx*4], eax
    mov     live_cnt, ecx
    pop     edx
    ret
t4_freeone ENDP

; ---------------------------------------------------------------------
; t2l_fail - report one T2L subtest failure on its own line
; in:  EBX = subtest number, EAX = got value, ECX = expected value
;      (exp = 0 means "expected success")
; out: err_count incremented
; clobbers: EAX, ECX, EDX, ESI ; preserves EBX, EDI, EBP
; ---------------------------------------------------------------------
t2l_fail PROC
    push    ebx
    push    eax                 ; got
    push    ecx                 ; expected
    mov     esi, OFFSET msg_t2lf
    mov     ecx, msg_t2lf_len
    call    puts
    mov     eax, ebx
    call    p_dec
    mov     esi, OFFSET msg_exp
    mov     ecx, msg_exp_len
    call    puts
    pop     eax
    call    p_hex               ; expected
    mov     esi, OFFSET msg_got
    mov     ecx, msg_got_len
    call    puts
    pop     eax
    call    p_hex               ; got
    call    p_crlf
    inc     err_count
    pop     ebx
    ret
t2l_fail ENDP

; ---------------------------------------------------------------------
; main flow
; ---------------------------------------------------------------------
start:
    invoke  GetStdHandle, STD_OUTPUT_HANDLE
    mov     hstdout, eax

    mov     esi, OFFSET msg_banner
    mov     ecx, msg_banner_len
    call    puts

    call    mm_init
    jnc     t_init_ok
    mov     esi, OFFSET msg_mmifail
    mov     ecx, msg_mmifail_len
    call    puts
    invoke  ExitProcess, 1
t_init_ok:

    ; ================= T1: alloc 1024 x3 =================
    xor     ebx, ebx            ; i = 0
t1_loop:
    cmp     ebx, 3
    jae     t2_free1
    mov     esi, OFFSET msg_t1
    mov     ecx, msg_t1_len
    call    puts
    mov     ecx, 1024
    call    mm_alloc
    jnc     t1_got
    inc     err_count
    mov     esi, OFFSET msg_afail
    mov     ecx, msg_afail_len
    call    puts
    call    p_crlf
    inc     ebx
    jmp     t1_loop
t1_got:
    push    eax                 ; h
    call    p_dec               ; h
    mov     esi, OFFSET msg_off
    mov     ecx, msg_off_len
    call    puts
    mov     eax, [esp]          ; h
    call    get_off
    mov     ecx, ebx            ; expected = i * 2048
    shl     ecx, 11
    cmp     eax, ecx
    je      t1_offok
    inc     err_count
    mov     esi, OFFSET msg_offmis
    mov     ecx, msg_offmis_len
    call    puts
t1_offok:
    call    p_hex
    call    p_crlf
    mov     eax, [esp]          ; h
    mov     ecx, live_cnt
    mov     edx, OFFSET lv
    mov     [edx+ecx*4], eax
    inc     live_cnt
    pop     eax
    inc     ebx
    jmp     t1_loop

    ; ================= T2: free h=1, alloc 512 =================
t2_free1:
    mov     esi, OFFSET msg_t2free
    mov     ecx, msg_t2free_len
    call    puts
    mov     eax, 1
    call    p_dec
    call    p_crlf
    mov     ebx, 1
    call    mm_free
    jnc     t2_ok
    push    eax
    call    p_hex
    pop     eax
    inc     err_count
t2_ok:
    ; remove lv[1] (manually freed): lv[1] = lv[live_cnt-1], live_cnt--
    mov     ecx, live_cnt
    dec     ecx
    mov     edx, OFFSET lv
    mov     eax, [edx+ecx*4]
    mov     edx, OFFSET lv
    mov     [edx+4], eax
    dec     live_cnt
    ; alloc 512 -> must reuse the 2048-byte hole at off 2048
    mov     esi, OFFSET msg_t2a
    mov     ecx, msg_t2a_len
    call    puts
    mov     ecx, 512
    call    mm_alloc
    jnc     t2_got
    inc     err_count
    mov     esi, OFFSET msg_afail
    mov     ecx, msg_afail_len
    call    puts
    call    p_crlf
    jmp     t3
t2_got:
    push    eax                 ; h
    call    p_dec
    mov     esi, OFFSET msg_off
    mov     ecx, msg_off_len
    call    puts
    mov     eax, [esp]
    call    get_off
    cmp     eax, 800h           ; 2048
    je      t2_offok
    inc     err_count
    mov     esi, OFFSET msg_offmis
    mov     ecx, msg_offmis_len
    call    puts
t2_offok:
    call    p_hex
    call    p_crlf
    mov     eax, [esp]          ; h
    mov     ecx, live_cnt
    mov     edx, OFFSET lv
    mov     [edx+ecx*4], eax
    inc     live_cnt
    pop     eax

    ; ================= T2L: M2 handle/lock semantics =================
    ; Subtests (ARCHITECTURE.md section 8, M2 acceptance):
    ;   1: exhaust the table; the next alloc fails with E_HNDFULL
    ;      (expected successes = 256 - live handles before)
    ;   2: drain: every free succeeds
    ;   3: alloc + mm_lock -> both succeed
    ;   4: mm_free while locked -> E_LOCKED
    ;   5: mm_unlock (1 -> 0) -> success
    ;   6: mm_unlock again (count already 0) -> E_UNLOCKFLOW
    ;   7: mm_free after unlock -> success
    ;   8: mm_lock on invalid handle 256 -> E_BADHND
    ;   9: mm_unlock on invalid handle 0FFFFFFFFh -> E_BADHND
    ;  10: mm_free on invalid handle 256 -> E_BADHND
    ;  11: mm_free on invalid handle 0FFFFFFFFh -> E_BADHND
    ;  12: mm_free on a free slot (handle 0 after the drain) -> E_BADHND
    ;  13: double free -> the second free fails with E_BADHND
t2l:
    mov     esi, OFFSET msg_t2l
    mov     ecx, msg_t2l_len
    call    puts

    ; --- subtest 1: exhaust the handle table ---
    mov     edx, 256
    sub     edx, live_cnt       ; expected successes
    push    edx                 ; [esp] = expected
    xor     ebx, ebx            ; success count
t2l_ex:
    mov     ecx, 16
    call    mm_alloc
    jnc     t2l_exok
    cmp     eax, E_HNDFULL
    je      t2l_chk1
    push    ebx                 ; keep the success count
    mov     ebx, 1
    mov     ecx, E_HNDFULL
    call    t2l_fail            ; got = EAX
    pop     ebx
    jmp     t2l_chk1
t2l_exok:
    inc     ebx
    mov     ecx, live_cnt
    mov     edx, OFFSET lv
    mov     [edx+ecx*4], eax
    inc     live_cnt
    jmp     t2l_ex
t2l_chk1:
    pop     edx
    cmp     ebx, edx
    je      t2l_dr
    mov     eax, ebx            ; got = success count
    mov     ecx, edx            ; expected
    mov     ebx, 1
    call    t2l_fail

    ; --- subtest 2: drain every live handle ---
t2l_dr:
    cmp     dword ptr live_cnt, 0
    je      t2l_s3
    mov     ecx, live_cnt
    dec     ecx
    mov     edx, OFFSET lv
    mov     ebx, [edx+ecx*4]
    call    mm_free
    jnc     t2l_drok
    mov     ebx, 2
    xor     ecx, ecx            ; expected: success
    call    t2l_fail            ; got = EAX
t2l_drok:
    dec     live_cnt
    jmp     t2l_dr
    ; --- subtest 3: alloc + lock ---
t2l_s3:
    mov     ecx, 16
    call    mm_alloc
    jnc     t2l_a3
    mov     ebx, 3
    xor     ecx, ecx            ; expected: success
    call    t2l_fail            ; got = EAX
    jmp     t2l_s8              ; no handle: skip subtests 4-7
t2l_a3:
    mov     t2l_h, eax
    mov     ebx, eax
    call    mm_lock             ; must succeed
    jnc     t2l_s4
    mov     ebx, 3
    xor     ecx, ecx
    call    t2l_fail
    ; --- subtest 4: free while locked ---
t2l_s4:
    mov     ebx, t2l_h
    call    mm_free             ; must fail with E_LOCKED
    jnc     t2l_s4a
    cmp     eax, E_LOCKED
    je      t2l_s5              ; correct
    mov     ebx, 4
    mov     ecx, E_LOCKED
    call    t2l_fail            ; got = EAX
    jmp     t2l_s5
t2l_s4a:
    xor     eax, eax            ; got = 0 (no error raised)
    mov     ebx, 4
    mov     ecx, E_LOCKED
    call    t2l_fail
    ; --- subtest 5: unlock (1 -> 0) ---
t2l_s5:
    mov     ebx, t2l_h
    call    mm_unlock           ; must succeed
    jnc     t2l_s6
    mov     ebx, 5
    xor     ecx, ecx
    call    t2l_fail
    ; --- subtest 6: unlock again (count already 0) ---
t2l_s6:
    mov     ebx, t2l_h
    call    mm_unlock           ; must fail with E_UNLOCKFLOW
    jnc     t2l_s6a
    cmp     eax, E_UNLOCKFLOW
    je      t2l_s7              ; correct
    mov     ebx, 6
    mov     ecx, E_UNLOCKFLOW
    call    t2l_fail            ; got = EAX
    jmp     t2l_s7
t2l_s6a:
    xor     eax, eax
    mov     ebx, 6
    mov     ecx, E_UNLOCKFLOW
    call    t2l_fail
    ; --- subtest 7: free after unlock ---
t2l_s7:
    mov     ebx, t2l_h
    call    mm_free             ; must succeed
    jnc     t2l_s7ok
    mov     ebx, 7
    xor     ecx, ecx
    call    t2l_fail
t2l_s7ok:
    ; --- subtest 8: mm_lock on invalid handle 256 ---
t2l_s8:
    mov     ebx, 256
    call    mm_lock             ; must fail with E_BADHND
    jnc     t2l_s8a
    cmp     eax, E_BADHND
    je      t2l_s9              ; correct
    mov     ebx, 8
    mov     ecx, E_BADHND
    call    t2l_fail            ; got = EAX
    jmp     t2l_s9
t2l_s8a:
    xor     eax, eax
    mov     ebx, 8
    mov     ecx, E_BADHND
    call    t2l_fail
    ; --- subtest 9: mm_unlock on invalid handle 0FFFFFFFFh ---
t2l_s9:
    mov     ebx, 0FFFFFFFFh
    call    mm_unlock           ; must fail with E_BADHND
    jnc     t2l_s9a
    cmp     eax, E_BADHND
    je      t2l_s10             ; correct
    mov     ebx, 9
    mov     ecx, E_BADHND
    call    t2l_fail            ; got = EAX
    jmp     t2l_s10
t2l_s9a:
    xor     eax, eax
    mov     ebx, 9
    mov     ecx, E_BADHND
    call    t2l_fail
    ; --- subtest 10: mm_free on invalid handle 256 ---
t2l_s10:
    mov     ebx, 256
    call    mm_free             ; must fail with E_BADHND
    jnc     t2l_s10a
    cmp     eax, E_BADHND
    je      t2l_s11             ; correct
    mov     ebx, 10
    mov     ecx, E_BADHND
    call    t2l_fail            ; got = EAX
    jmp     t2l_s11
t2l_s10a:
    xor     eax, eax
    mov     ebx, 10
    mov     ecx, E_BADHND
    call    t2l_fail
    ; --- subtest 11: mm_free on invalid handle 0FFFFFFFFh ---
t2l_s11:
    mov     ebx, 0FFFFFFFFh
    call    mm_free             ; must fail with E_BADHND
    jnc     t2l_s11a
    cmp     eax, E_BADHND
    je      t2l_s12             ; correct
    mov     ebx, 11
    mov     ecx, E_BADHND
    call    t2l_fail            ; got = EAX
    jmp     t2l_s12
t2l_s11a:
    xor     eax, eax
    mov     ebx, 11
    mov     ecx, E_BADHND
    call    t2l_fail
    ; --- subtest 12: mm_free on a free slot ---
t2l_s12:
    mov     ebx, 0              ; freed during the drain -> status 0
    call    mm_free             ; must fail with E_BADHND
    jnc     t2l_s12a
    cmp     eax, E_BADHND
    je      t2l_s13             ; correct
    mov     ebx, 12
    mov     ecx, E_BADHND
    call    t2l_fail            ; got = EAX
    jmp     t2l_s13
t2l_s12a:
    xor     eax, eax
    mov     ebx, 12
    mov     ecx, E_BADHND
    call    t2l_fail
    ; --- subtest 13: double free ---
t2l_s13:
    mov     ecx, 16
    call    mm_alloc
    jnc     t2l_a13
    mov     ebx, 13
    xor     ecx, ecx            ; expected: success
    call    t2l_fail            ; got = EAX
    jmp     t2l_end
t2l_a13:
    mov     ebx, eax
    call    mm_free             ; first free: must succeed
    jnc     t2l_a13b
    mov     ebx, 13
    xor     ecx, ecx
    call    t2l_fail
    jmp     t2l_end             ; cannot test double-free without the block
t2l_a13b:
    call    mm_free             ; second free: must fail with E_BADHND
    jnc     t2l_s13a
    cmp     eax, E_BADHND
    je      t2l_end             ; correct
    mov     ebx, 13
    mov     ecx, E_BADHND
    call    t2l_fail            ; got = EAX
    jmp     t2l_end
t2l_s13a:
    xor     eax, eax            ; got = 0 (no error raised)
    mov     ebx, 13
    mov     ecx, E_BADHND
    call    t2l_fail
t2l_end:
    call    p_crlf


    ; ================= T3: free all, pool whole again =================
t3:
    mov     esi, OFFSET msg_t3free
    mov     ecx, msg_t3free_len
    call    puts
t3_floop:
    cmp     dword ptr live_cnt, 0
    je      t3_done
    mov     ecx, live_cnt
    dec     ecx
    mov     edx, OFFSET lv
    mov     ebx, [edx+ecx*4]
    call    mm_free
    jnc     t3_fok
    inc     err_count
t3_fok:
    dec     live_cnt
    jmp     t3_floop
t3_done:
    mov     esi, OFFSET msg_larg
    mov     ecx, msg_larg_len
    call    puts
    call    mm_largest
    cmp     eax, POOL_BYTES
    je      t3_lok
    inc     err_count
t3_lok:
    call    p_hex
    mov     esi, OFFSET msg_free
    mov     ecx, msg_free_len
    call    puts
    call    mm_freeram
    cmp     eax, POOL_BYTES
    je      t3_frok
    inc     err_count
t3_frok:
    call    p_hex
    call    p_crlf
    ; free_head[16] == 0 and bm_free[16] bit0 set:
    mov     edx, OFFSET free_head
    mov     eax, [edx+MAX_ORDER*4]
    test    eax, eax
    jz      t3_hok
    inc     err_count
t3_hok:
    mov     edx, OFFSET bm_free
    add     edx, MAX_ORDER*8192
    movzx   eax, byte ptr [edx]
    and     al, 80h
    cmp     al, 80h
    je      t3_bok
    inc     err_count
t3_bok:

    ; ================= T4: 1000 random alloc/free rounds =================
t4:
    xor     ebp, ebp            ; i = 0
t4_loop:
    cmp     ebp, 1000
    jae     t4_end
    call    s_rand
    xor     edx, edx
    mov     ecx, 100
    div     ecx                 ; EDX = r (0..99)
    cmp     dword ptr live_cnt, 0
    je      t4_alloc
    cmp     edx, 45
    jae     t4_maybe_free
t4_alloc:
    call    s_rand
    xor     edx, edx
    mov     ecx, 1008
    div     ecx
    lea     ecx, [edx+16]       ; size = 16 + rand%1008
    cmp     dword ptr live_cnt, 200
    jb      t4_da
    call    t4_freeone          ; keep the live list bounded
t4_da:
    call    mm_alloc
    jnc     t4_aok1
    inc     t4_afail
    jmp     t4_next
t4_aok1:
    inc     t4_aok
    mov     edx, OFFSET lv
    mov     ecx, live_cnt
    mov     [edx+ecx*4], eax
    inc     live_cnt
    jmp     t4_next
t4_maybe_free:
    cmp     edx, 85
    jae     t4_alloc
    call    t4_freeone
t4_next:
    inc     ebp
    jmp     t4_loop
t4_end:
    mov     esi, OFFSET msg_t4
    mov     ecx, msg_t4_len
    call    puts
    mov     eax, t4_aok
    call    p_dec
    mov     esi, OFFSET msg_t4b
    mov     ecx, msg_t4b_len
    call    puts
    mov     eax, t4_afail
    call    p_dec
    mov     esi, OFFSET msg_t4c
    mov     ecx, msg_t4c_len
    call    puts
    mov     eax, t4_freed
    call    p_dec
    call    p_crlf
    ; audit while blocks are still live:
    mov     esi, OFFSET msg_t4chk
    mov     ecx, msg_t4chk_len
    call    puts
    call    mm_check
    push    eax
    call    p_dec
    pop     eax
    add     err_count, eax
    call    p_crlf

    ; ================= T5: free all, final audit =================
t5:
    mov     esi, OFFSET msg_t5
    mov     ecx, msg_t5_len
    call    puts
t5_floop:
    cmp     dword ptr live_cnt, 0
    je      t5_fdone
    mov     ecx, live_cnt
    dec     ecx
    mov     edx, OFFSET lv
    mov     ebx, [edx+ecx*4]
    call    mm_free
    jnc     t5_fok
    inc     err_count
t5_fok:
    dec     live_cnt
    jmp     t5_floop
t5_fdone:
    call    mm_largest
    cmp     eax, POOL_BYTES
    je      t5_lok
    inc     err_count
t5_lok:
    call    p_hex
    mov     esi, OFFSET msg_free
    mov     ecx, msg_free_len
    call    puts
    call    mm_freeram
    cmp     eax, POOL_BYTES
    je      t5_frok
    inc     err_count
t5_frok:
    call    p_hex
    mov     esi, OFFSET msg_chk
    mov     ecx, msg_chk_len
    call    puts
    call    mm_check
    push    eax
    call    p_dec
    pop     eax
    add     err_count, eax
    call    p_crlf

    ; ================= summary =================
    call    p_crlf
    cmp     dword ptr err_count, 0
    jne     t_fail
    mov     esi, OFFSET msg_pass
    mov     ecx, msg_pass_len
    call    puts
    invoke  ExitProcess, 0
t_fail:
    mov     esi, OFFSET msg_fail
    mov     ecx, msg_fail_len
    call    puts
    mov     eax, err_count
    call    p_dec
    call    p_crlf
    invoke  ExitProcess, 1

        END start
