; =====================================================================
; MEMOS-86 - src/main.asm - entry + regression transcript  [TASK M0/M4]
; ---------------------------------------------------------------------
; Modes (command line / handle types):
;   memos.exe        -> interactive shell (ui_shell)
;   memos.exe test   -> M1-M5 acceptance transcript, exit 0 = pass
;   memos.exe < pipe -> batch mode (piped commands, text output)
; Test transcript (kept as the regression harness):
;   T1: alloc 1024 x3            -> h=0/1/2, off=0/2048/4096
;   T2: free h=1; alloc 512      -> new block at off=2048 (split reuse)
;   T2L: M2 handle/lock subtests 1-13 (t_fail reports each failure)
;   T3: free all                 -> largest=freeram=1MB, head16=0, bit set
;   T4: 1000 random alloc/free   -> counters printed, audit clean
;   T5: free all, final audit    -> mm_check == 0
;   T6G: M3 guard/diag subtests 1-12 (corruption, ffree, leaks, stats)
; Exit code 0 = all assertions passed, 1 = failures (test mode).
; Printing helpers here belong to the transcript (the shell uses ui_*).
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

EXTERN  mm_init:PROC, mm_alloc:PROC, mm_free:PROC, mm_ffree:PROC
EXTERN  mm_largest:PROC, mm_lock:PROC, mm_unlock:PROC
EXTERN  mm_freeram:PROC, mm_check:PROC, mm_leaks:PROC, bit_test:PROC
EXTERN  s_rand:PROC, s_console_init:PROC, shell_main:PROC
EXTERN  mm_setstrat:PROC, mm_defrag:PROC, mm_resize:PROC, bench_run:PROC
EXTERN  hstdout:DWORD, written:DWORD
EXTERN  handles:BYTE, free_head:DWORD, bm_free:BYTE, pool_base:DWORD
EXTERN  chk_map:BYTE, chk_log:BYTE, leak_buf:BYTE
EXTERN  s_alloc:DWORD, s_free:DWORD, s_fail:DWORD, s_corrupt:DWORD
EXTERN  s_moved:DWORD, s_use:DWORD, s_peak:DWORD, s_req:DWORD

.DATA
run_mode        DD 0                ; 0 = shell, 1 = regression transcript
err_count       DD 0
t4_aok          DD 0
t4_afail        DD 0
t4_freed        DD 0
t2l_h           DD ?                ; handle under test (T2L subtests 3-7)
t3_h            DD ?                ; handle under test (T3G)
t3_s0           DD 8 DUP(?)         ; stats snapshot at T3G entry
failpfx         DD ?                ; t_fail line prefix pointer
failpfxlen      DD ?                ; t_fail line prefix length
live_cnt        DD 0
lv              DD 256 DUP(?)       ; live handle list (test driver only)
hexbuf          DB 8 DUP('0')
decbuf          DB 12 DUP(?)

msg_crlf        DB 0Dh, 0Ah
msg_0x          DB '0x'
msg_banner      DB 'MEMOS-86 M1-M5 regression transcript', 0Dh, 0Ah
msg_banner_len  EQU $ - msg_banner
msg_banner_sh   DB 'MEMOS-86 interactive shell (IA-32, 1MB buddy pool)', 0Dh, 0Ah
                DB 'type help for commands - map renders the memory view', 0Dh, 0Ah
msg_banner_sh_len EQU $ - msg_banner_sh
msg_t7h         DB '[T7M] M5 reorg/bench tests', 0Dh, 0Ah
msg_t7h_len     EQU $ - msg_t7h
msg_t7f         DB '[T7M] subtest '
msg_t7f_len     EQU $ - msg_t7f
msg_t1          DB '[T1] alloc 1024 -> h='
msg_t1_len      EQU $ - msg_t1
msg_t1d         DB "*"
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
msg_t3gf        DB '[T3G] subtest '
msg_t3gf_len    EQU $ - msg_t3gf
msg_t3gh        DB '[T3G] guard/diag tests', 0Dh, 0Ah
msg_t3gh_len    EQU $ - msg_t3gh
msg_t3gl        DB '[T3G] leaks='
msg_t3gl_len    EQU $ - msg_t3gl
msg_t3gc        DB '[T3G] check_errors='
msg_t3gc_len    EQU $ - msg_t3gc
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
; lv_push - append EAX (handle) to the live-handle list
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
lv_push PROC
    mov     ecx, live_cnt
    mov     edx, OFFSET lv
    mov     [edx+ecx*4], eax
    inc     live_cnt
    ret
lv_push ENDP

; ---------------------------------------------------------------------
; tgchk - compare a value against its expectation, report on mismatch
; in:  EAX = got, ECX = expected, EBX = subtest number
; clobbers: EAX, ECX, EDX, ESI (via t_fail) ; preserves EBX, EDI, EBP
; ---------------------------------------------------------------------
tgchk PROC
    push    eax
    push    ecx
    cmp     eax, ecx
    je      tgk1
    mov     eax, [esp+4]        ; got
    mov     ecx, [esp]          ; expected
    call    t_fail
tgk1:
    pop     ecx
    pop     eax
    ret
tgchk ENDP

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
; t_fail - report one subtest failure on its own line
; in:  EBX = subtest number, EAX = got value, ECX = expected value
;      (exp = 0 means "expected success"); the line prefix comes from
;      failpfx/failpfxlen (set once per test section)
; out: err_count incremented
; clobbers: EAX, ECX, EDX, ESI ; preserves EBX, EDI, EBP
; ---------------------------------------------------------------------
t_fail PROC
    push    ebx
    push    eax                 ; got
    push    ecx                 ; expected
    mov     esi, failpfx
    mov     ecx, failpfxlen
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
t_fail ENDP

; ---------------------------------------------------------------------
; main flow
; ---------------------------------------------------------------------
start:
    call    s_console_init      ; handles, console detection, hide cursor
    invoke  GetCommandLineA
    call    scan_test           ; EAX = 1 if the command line says "test"
    mov     run_mode, eax

    call    mm_init
    jnc     t_init_ok
    mov     esi, OFFSET msg_mmifail
    mov     ecx, msg_mmifail_len
    call    puts
    invoke  ExitProcess, 9      ; E_DOSMEM: pool allocation failed
t_init_ok:
    cmp     dword ptr run_mode, 0
    jne     do_tests
    ; interactive console (or piped batch - the shell detects it):
    mov     esi, OFFSET msg_banner_sh
    mov     ecx, msg_banner_sh_len
    call    puts
    call    shell_main
    invoke  ExitProcess, 0
do_tests:
    mov     esi, OFFSET msg_banner
    mov     ecx, msg_banner_len
    call    puts
    xor     ebx, ebx            ; i = 0
    jmp     t1_loop             ; enter the transcript (scan_test follows)

; ---------------------------------------------------------------------
; scan_test - EAX = 1 if the command line contains "test", else 0
; clobbers: EAX, ESI
; ---------------------------------------------------------------------
scan_test PROC
    invoke  GetCommandLineA
    mov     esi, eax
sc_loop:
    cmp     dword ptr [esi], 74736574h   ; "test" little-endian
    je      sc_yes
    cmp     byte ptr [esi], 0
    je      sc_no
    inc     esi
    jmp     sc_loop
sc_yes:
    mov     eax, 1
    ret
sc_no:
    xor     eax, eax
    ret
scan_test ENDP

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
    mov     failpfx, OFFSET msg_t2lf
    mov     failpfxlen, msg_t2lf_len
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
    call    t_fail            ; got = EAX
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
    call    t_fail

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
    call    t_fail            ; got = EAX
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
    call    t_fail            ; got = EAX
    jmp     t2l_s8              ; no handle: skip subtests 4-7
t2l_a3:
    mov     t2l_h, eax
    mov     ebx, eax
    call    mm_lock             ; must succeed
    jnc     t2l_s4
    mov     ebx, 3
    xor     ecx, ecx
    call    t_fail
    ; --- subtest 4: free while locked ---
t2l_s4:
    mov     ebx, t2l_h
    call    mm_free             ; must fail with E_LOCKED
    jnc     t2l_s4a
    cmp     eax, E_LOCKED
    je      t2l_s5              ; correct
    mov     ebx, 4
    mov     ecx, E_LOCKED
    call    t_fail            ; got = EAX
    jmp     t2l_s5
t2l_s4a:
    xor     eax, eax            ; got = 0 (no error raised)
    mov     ebx, 4
    mov     ecx, E_LOCKED
    call    t_fail
    ; --- subtest 5: unlock (1 -> 0) ---
t2l_s5:
    mov     ebx, t2l_h
    call    mm_unlock           ; must succeed
    jnc     t2l_s6
    mov     ebx, 5
    xor     ecx, ecx
    call    t_fail
    ; --- subtest 6: unlock again (count already 0) ---
t2l_s6:
    mov     ebx, t2l_h
    call    mm_unlock           ; must fail with E_UNLOCKFLOW
    jnc     t2l_s6a
    cmp     eax, E_UNLOCKFLOW
    je      t2l_s7              ; correct
    mov     ebx, 6
    mov     ecx, E_UNLOCKFLOW
    call    t_fail            ; got = EAX
    jmp     t2l_s7
t2l_s6a:
    xor     eax, eax
    mov     ebx, 6
    mov     ecx, E_UNLOCKFLOW
    call    t_fail
    ; --- subtest 7: free after unlock ---
t2l_s7:
    mov     ebx, t2l_h
    call    mm_free             ; must succeed
    jnc     t2l_s7ok
    mov     ebx, 7
    xor     ecx, ecx
    call    t_fail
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
    call    t_fail            ; got = EAX
    jmp     t2l_s9
t2l_s8a:
    xor     eax, eax
    mov     ebx, 8
    mov     ecx, E_BADHND
    call    t_fail
    ; --- subtest 9: mm_unlock on invalid handle 0FFFFFFFFh ---
t2l_s9:
    mov     ebx, 0FFFFFFFFh
    call    mm_unlock           ; must fail with E_BADHND
    jnc     t2l_s9a
    cmp     eax, E_BADHND
    je      t2l_s10             ; correct
    mov     ebx, 9
    mov     ecx, E_BADHND
    call    t_fail            ; got = EAX
    jmp     t2l_s10
t2l_s9a:
    xor     eax, eax
    mov     ebx, 9
    mov     ecx, E_BADHND
    call    t_fail
    ; --- subtest 10: mm_free on invalid handle 256 ---
t2l_s10:
    mov     ebx, 256
    call    mm_free             ; must fail with E_BADHND
    jnc     t2l_s10a
    cmp     eax, E_BADHND
    je      t2l_s11             ; correct
    mov     ebx, 10
    mov     ecx, E_BADHND
    call    t_fail            ; got = EAX
    jmp     t2l_s11
t2l_s10a:
    xor     eax, eax
    mov     ebx, 10
    mov     ecx, E_BADHND
    call    t_fail
    ; --- subtest 11: mm_free on invalid handle 0FFFFFFFFh ---
t2l_s11:
    mov     ebx, 0FFFFFFFFh
    call    mm_free             ; must fail with E_BADHND
    jnc     t2l_s11a
    cmp     eax, E_BADHND
    je      t2l_s12             ; correct
    mov     ebx, 11
    mov     ecx, E_BADHND
    call    t_fail            ; got = EAX
    jmp     t2l_s12
t2l_s11a:
    xor     eax, eax
    mov     ebx, 11
    mov     ecx, E_BADHND
    call    t_fail
    ; --- subtest 12: mm_free on a free slot ---
t2l_s12:
    mov     ebx, 0              ; freed during the drain -> status 0
    call    mm_free             ; must fail with E_BADHND
    jnc     t2l_s12a
    cmp     eax, E_BADHND
    je      t2l_s13             ; correct
    mov     ebx, 12
    mov     ecx, E_BADHND
    call    t_fail            ; got = EAX
    jmp     t2l_s13
t2l_s12a:
    xor     eax, eax
    mov     ebx, 12
    mov     ecx, E_BADHND
    call    t_fail
    ; --- subtest 13: double free ---
t2l_s13:
    mov     ecx, 16
    call    mm_alloc
    jnc     t2l_a13
    mov     ebx, 13
    xor     ecx, ecx            ; expected: success
    call    t_fail            ; got = EAX
    jmp     t2l_end
t2l_a13:
    mov     ebx, eax
    call    mm_free             ; first free: must succeed
    jnc     t2l_a13b
    mov     ebx, 13
    xor     ecx, ecx
    call    t_fail
    jmp     t2l_end             ; cannot test double-free without the block
t2l_a13b:
    call    mm_free             ; second free: must fail with E_BADHND
    jnc     t2l_s13a
    cmp     eax, E_BADHND
    je      t2l_end             ; correct
    mov     ebx, 13
    mov     ecx, E_BADHND
    call    t_fail            ; got = EAX
    jmp     t2l_end
t2l_s13a:
    xor     eax, eax            ; got = 0 (no error raised)
    mov     ebx, 13
    mov     ecx, E_BADHND
    call    t_fail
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

    ; ================= T6G: M3 guard/diag tests =================
    ; Pool is empty and every handle slot is free here (post-T5).
    ; Subtests (ARCHITECTURE.md section 8, M3 acceptance):
    ;   1: alloc 100B succeeds
    ;   2: counter delta after the alloc (s_alloc +1, s_req +100, s_use +100)
    ;   3: setup - overwrite the tail canary of the block
    ;   4: mm_free on the corrupted block -> E_CORRUPT
    ;   5: counter delta after the rejection (s_fail +1, s_corrupt +1,
    ;      s_use still +100: the block was NOT freed)
    ;   6: mm_check reports exactly 1 error, kind 2, chk_log/chk_map filled
    ;   7: mm_ffree succeeds (s_corrupt +1, s_free +1, s_use back to 0)
    ;   8: realloc reuses the same handle slot
    ;   9: normal free of the reused block
    ;  10: mm_leaks lists exactly the 3 live handles (h + size)
    ;  11: mm_leaks reports 0 after they are freed
    ;  12: full stats audit vs hand-computed deltas + mm_check == 0
t3g:
    mov     esi, OFFSET msg_t3gh
    mov     ecx, msg_t3gh_len
    call    puts
    mov     failpfx, OFFSET msg_t3gf
    mov     failpfxlen, msg_t3gf_len
    ; snapshot all 8 stats dwords (s_alloc..s_req are consecutive):
    mov     esi, OFFSET s_alloc
    mov     edi, OFFSET t3_s0
    mov     ecx, 8
    cld
    rep     movsd

    ; --- subtest 1: alloc 100B ---
    mov     ecx, 100
    call    mm_alloc
    jnc     t3g_a1
    mov     ebx, 1
    xor     ecx, ecx            ; expected: success
    call    t_fail              ; got = EAX
    jmp     t3g_done            ; cannot continue without the block
t3g_a1:
    mov     t3_h, eax

    ; --- subtest 2: counters after the alloc ---
    mov     eax, s_alloc
    sub     eax, t3_s0[0]       ; +1
    mov     ecx, 1
    mov     ebx, 2
    call    tgchk
    mov     eax, s_req
    sub     eax, t3_s0[28]      ; +100
    mov     ecx, 100
    mov     ebx, 2
    call    tgchk
    mov     eax, s_use
    sub     eax, t3_s0[20]      ; +100
    mov     ecx, 100
    mov     ebx, 2
    call    tgchk

    ; --- subtest 3: corrupt the tail canary ---
    mov     eax, t3_h
    call    get_off             ; EAX = block offset
    add     eax, 108            ; 8B header + 100B payload = tail position
    add     eax, pool_base
    mov     dword ptr [eax], 5A5A5A5Ah

    ; --- subtest 4: mm_free must fail with E_CORRUPT ---
    mov     ebx, t3_h
    call    mm_free
    jnc     t3g_s4a
    cmp     eax, E_CORRUPT
    je      t3g_s5              ; correct
    mov     ebx, 4
    mov     ecx, E_CORRUPT
    call    t_fail              ; got = EAX
    jmp     t3g_s5
t3g_s4a:
    xor     eax, eax            ; got = 0 (no error raised)
    mov     ebx, 4
    mov     ecx, E_CORRUPT
    call    t_fail
    ; --- subtest 5: counters after the rejection ---
t3g_s5:
    mov     eax, s_fail
    sub     eax, t3_s0[8]       ; +1
    mov     ecx, 1
    mov     ebx, 5
    call    tgchk
    mov     eax, s_corrupt
    sub     eax, t3_s0[12]      ; +1
    mov     ecx, 1
    mov     ebx, 5
    call    tgchk
    mov     eax, s_use
    sub     eax, t3_s0[20]      ; still +100: the block was NOT freed
    mov     ecx, 100
    mov     ebx, 5
    call    tgchk

    ; --- subtest 6: mm_check == 1, kind 2, chk_log/chk_map filled ---
    call    mm_check
    mov     ebx, eax            ; stash the count (puts clobbers EAX)
    mov     esi, OFFSET msg_t3gc
    mov     ecx, msg_t3gc_len
    call    puts
    mov     eax, ebx
    call    p_dec
    call    p_crlf
    mov     ecx, 1
    mov     eax, ebx
    mov     ebx, 6
    call    tgchk               ; EAX = error count
    mov     eax, t3_h
    call    get_off             ; expected off
    mov     edx, dword ptr chk_log[0]
    cmp     edx, eax
    je      t3g_l1
    mov     ebx, 6
    mov     ecx, eax            ; expected off
    mov     eax, edx            ; got
    call    t_fail
t3g_l1:
    mov     eax, dword ptr chk_log[4]
    cmp     eax, t3_h
    je      t3g_l2
    mov     ebx, 6
    mov     ecx, t3_h
    call    t_fail              ; got = logged handle
t3g_l2:
    mov     eax, dword ptr chk_log[8]
    cmp     eax, 2
    je      t3g_l3
    mov     ebx, 6
    mov     ecx, 2              ; kind 2 = canary
    call    t_fail              ; got = logged kind
t3g_l3:
    mov     eax, t3_h
    call    get_off
    shr     eax, 4              ; granule
    mov     edx, eax
    mov     eax, OFFSET chk_map
    call    bit_test
    test    al, al
    jnz     t3g_l4
    mov     ebx, 6
    mov     ecx, 1              ; expected: bit set
    xor     eax, eax            ; got: 0
    call    t_fail
t3g_l4:

    ; --- subtest 7: mm_ffree succeeds (+ counters) ---
    mov     ebx, t3_h
    call    mm_ffree
    jnc     t3g_f1
    mov     ebx, 7
    xor     ecx, ecx
    call    t_fail              ; got = EAX
    jmp     t3g_s8
t3g_f1:
    mov     eax, s_corrupt
    sub     eax, t3_s0[12]      ; cumulative +2 (rejection + ffree)
    mov     ecx, 2
    mov     ebx, 7
    call    tgchk
    mov     eax, s_free
    sub     eax, t3_s0[4]       ; +1
    mov     ecx, 1
    mov     ebx, 7
    call    tgchk
    mov     eax, s_use
    sub     eax, t3_s0[20]      ; back to 0
    mov     ecx, 0
    mov     ebx, 7
    call    tgchk
    ; --- subtest 8: realloc reuses the same handle slot ---
t3g_s8:
    mov     ecx, 100
    call    mm_alloc
    jnc     t3g_r1
    mov     ebx, 8
    xor     ecx, ecx
    call    t_fail
    jmp     t3g_s9
t3g_r1:
    cmp     eax, t3_h           ; slot must be reused
    je      t3g_r2
    mov     ebx, 8
    mov     ecx, t3_h
    call    t_fail              ; got = allocated handle
    jmp     t3g_s9
t3g_r2:
    mov     t3_h, eax
    ; --- subtest 9: normal free ---
t3g_s9:
    mov     ebx, t3_h
    call    mm_free
    jnc     t3g_f3
    mov     ebx, 9
    xor     ecx, ecx
    call    t_fail
t3g_f3:
    ; --- subtest 10: leak list with 3 live handles ---
    mov     ecx, 16
    call    mm_alloc
    jnc     t3g_la
    mov     ebx, 10
    xor     ecx, ecx
    call    t_fail
t3g_la:
    mov     ebx, eax
    call    lv_push
    mov     ecx, 32
    call    mm_alloc
    jnc     t3g_lb
    mov     ebx, 10
    xor     ecx, ecx
    call    t_fail
t3g_lb:
    mov     ebx, eax
    call    lv_push
    mov     ecx, 64
    call    mm_alloc
    jnc     t3g_lc
    mov     ebx, 10
    xor     ecx, ecx
    call    t_fail
t3g_lc:
    mov     ebx, eax
    call    lv_push
    call    mm_leaks            ; EAX = live count
    mov     ebx, eax            ; stash the count (puts clobbers EAX)
    mov     esi, OFFSET msg_t3gl
    mov     ecx, msg_t3gl_len
    call    puts
    mov     eax, ebx
    call    p_dec
    call    p_crlf
    mov     ecx, 3
    mov     eax, ebx
    mov     ebx, 10
    call    tgchk
    mov     ecx, lv[0]              ; expected h0
    mov     eax, dword ptr leak_buf[0]
    mov     ebx, 10
    call    tgchk
    mov     ecx, 16                 ; expected size0
    mov     eax, dword ptr leak_buf[4]
    call    tgchk
    mov     ecx, lv[4]              ; expected h1
    mov     eax, dword ptr leak_buf[8]
    call    tgchk
    mov     ecx, 32                 ; expected size1
    mov     eax, dword ptr leak_buf[12]
    call    tgchk
    mov     ecx, lv[8]              ; expected h2
    mov     eax, dword ptr leak_buf[16]
    call    tgchk
    mov     ecx, 64                 ; expected size2
    mov     eax, dword ptr leak_buf[20]
    call    tgchk
    ; --- subtest 11: free them; leaks -> 0 ---
t3g_s11:
t3g_floop:
    cmp     dword ptr live_cnt, 0
    je      t3g_lz
    mov     ecx, live_cnt
    dec     ecx
    mov     edx, OFFSET lv
    mov     ebx, [edx+ecx*4]
    call    mm_free
    jnc     t3g_fok
    mov     ebx, 11
    xor     ecx, ecx
    call    t_fail
t3g_fok:
    dec     live_cnt
    jmp     t3g_floop
t3g_lz:
    call    mm_leaks
    mov     ecx, 0
    mov     ebx, 11
    call    tgchk
    ; --- subtest 12: full stats audit + final integrity check ---
    mov     eax, s_alloc
    sub     eax, t3_s0[0]       ; +5 (100/100/16/32/64)
    mov     ecx, 5
    mov     ebx, 12
    call    tgchk
    mov     eax, s_free
    sub     eax, t3_s0[4]       ; +5 (ffree/normal/3 leak-set frees)
    mov     ecx, 5
    mov     ebx, 12
    call    tgchk
    mov     eax, s_fail
    sub     eax, t3_s0[8]       ; +1 (the rejected free)
    mov     ecx, 1
    mov     ebx, 12
    call    tgchk
    mov     eax, s_corrupt
    sub     eax, t3_s0[12]      ; +2 (rejection + ffree)
    mov     ecx, 2
    mov     ebx, 12
    call    tgchk
    mov     eax, s_moved
    sub     eax, t3_s0[16]      ; +0 (defrag comes at M5)
    mov     ecx, 0
    mov     ebx, 12
    call    tgchk
    mov     eax, s_use
    sub     eax, t3_s0[20]      ; net 0
    mov     ecx, 0
    mov     ebx, 12
    call    tgchk
    mov     eax, s_peak
    sub     eax, t3_s0[24]      ; +0 (T1 already peaked at 1024)
    mov     ecx, 0
    mov     ebx, 12
    call    tgchk
    mov     eax, s_req
    sub     eax, t3_s0[28]      ; +312 (100+100+16+32+64)
    mov     ecx, 312
    mov     ebx, 12
    call    tgchk
    call    mm_check
    mov     ecx, 0
    mov     ebx, 12
    call    tgchk
t3g_done:
    call    p_crlf

    ; ================= T7M: M5 reorg/bench tests =================
    ; Pool is empty and every handle slot is free here (post-T6G).
    ; Subtests:
    ;   1: 8 blocks, 3 holes -> defrag moves exactly 4 blocks;
    ;      largest == freeram afterwards; payload survives (acceptance 1)
    ;   2: defrag skips locked blocks, fills the hole below (acceptance 3)
    ;   3: resize in-place keeps payload; cross-order move keeps it too,
    ;      grown region zeroed (acceptance 6 + 2)
    ;   4: strategy switch busy/live, ok/empty, FF first-fit reuse
    ;      (acceptance 4)
    ;   5: bench smoke BD + FF, 500 ops, check errors = 0 (acceptance 5)
t7:
    mov     esi, OFFSET msg_t7h
    mov     ecx, msg_t7h_len
    call    puts
    mov     failpfx, OFFSET msg_t7f
    mov     failpfxlen, msg_t7f_len

    mov     esi, OFFSET msg_t1d
    mov     ecx, 1
    call    puts
    ; --- subtest 1: holes + defrag ---
    xor     ebx, ebx
t7_a8:
    mov     ecx, 512
    call    mm_alloc            ; 8 blocks of 1024 bytes (order 6)
    inc     ebx
    cmp     ebx, 8
    jb      t7_a8
    mov     eax, pool_base
    mov     byte ptr [eax+8], 77        ; fill h0 payload
    mov     ebx, 1
    call    mm_free
    mov     ebx, 3
    call    mm_free
    mov     ebx, 6
    call    mm_free
    call    mm_freeram
    mov     edi, eax            ; freeram
    call    mm_largest
    cmp     eax, edi            ; fragmented: largest < freeram
    jb      t7_1a
    mov     ebx, 1
    xor     ecx, ecx
    mov     eax, 1              ; got marker: largest >= freeram
    call    t_fail
t7_1a:
    mov     esi, OFFSET msg_t1d
    mov     ecx, 1
    call    puts
    call    mm_defrag
    cmp     eax, 4              ; exactly four blocks move down
    je      t7_1b
    mov     esi, OFFSET msg_t1d
    mov     ecx, 1
    call    puts
    mov     ebx, 1
    mov     ecx, 4
    call    t_fail              ; got = moved
t7_1b:
    call    mm_freeram
    mov     edi, eax
    call    mm_largest
    cmp     eax, edi            ; largest == freeram after defrag
    je      t7_1c
    mov     ebx, 1
    mov     ecx, edi
    call    t_fail              ; got = largest
t7_1c:
    mov     eax, pool_base
    cmp     byte ptr [eax+8], 77
    je      t7_1d
    mov     ebx, 1
    mov     ecx, 77
    xor     eax, eax
    call    t_fail              ; got = payload byte
t7_1d:
    mov     eax, 2
    call    get_off
    cmp     eax, 1024           ; h2 compacted into the first hole
    je      t7_1e
    mov     ebx, 1
    mov     ecx, 1024
    call    t_fail              ; got = new off
t7_1e:
    mov     ebx, 0
    call    mm_free
    mov     ebx, 2
    call    mm_free
    mov     ebx, 4
    call    mm_free
    mov     ebx, 5
    call    mm_free
    mov     ebx, 7
    call    mm_free
    mov     esi, OFFSET msg_t1d
    mov     ecx, 1
    call    puts

    ; --- subtest 2: locked block skipped ---
    xor     ebx, ebx
t7_a4:
    mov     ecx, 512
    call    mm_alloc            ; h0..h3 at 0/1024/2048/3072
    inc     ebx
    cmp     ebx, 4
    jb      t7_a4
    mov     ebx, 0
    call    mm_free             ; hole at offset 0
    mov     eax, 1
    call    get_off
    mov     ecx, pool_base
    add     ecx, eax
    add     ecx, 8
    mov     byte ptr [ecx], 171 ; fill h1 (0ABh)
    mov     ebx, 2
    call    mm_lock             ; h2 stays put
    call    mm_defrag
    cmp     eax, 1              ; only h1 moves into the hole
    je      t7_2a
    mov     ebx, 2
    mov     ecx, 1
    call    t_fail              ; got = moved
t7_2a:
    mov     eax, 1
    call    get_off
    test    eax, eax
    jz      t7_2b
    mov     ebx, 2
    xor     ecx, ecx
    call    t_fail              ; got = new off of h1
t7_2b:
    mov     eax, pool_base
    cmp     byte ptr [eax+8], 171
    je      t7_2c
    mov     ebx, 2
    mov     ecx, 171
    xor     eax, eax
    call    t_fail              ; got = payload byte
t7_2c:
    mov     eax, 2
    call    get_off
    cmp     eax, 2048           ; locked block: offset unchanged
    je      t7_2d
    mov     ebx, 2
    mov     ecx, 2048
    call    t_fail              ; got = off of h2
t7_2d:
    mov     eax, 3
    call    get_off
    cmp     eax, 3072           ; h3 already at the cursor: no move
    je      t7_2e
    mov     ebx, 2
    mov     ecx, 3072
    call    t_fail              ; got = off of h3
t7_2e:
    mov     ebx, 2
    call    mm_unlock
    mov     ebx, 1
    call    mm_free
    mov     ebx, 2
    mov     esi, OFFSET msg_t1d
    mov     ecx, 1
    call    puts
    call    mm_free
    mov     ebx, 3
    call    mm_free

    ; --- subtest 3: resize ---
    mov     ecx, 512
    call    mm_alloc
    mov     ebx, eax            ; h0
    xor     eax, eax
    call    get_off
    mov     ecx, pool_base
    add     ecx, eax
    add     ecx, 8
    mov     byte ptr [ecx], 60  ; fill h0 (3Ch)
    mov     ecx, 600
    call    mm_resize           ; 612 <= 1024: in-place
    test    eax, eax
    jz      t7_3a
    mov     ebx, 3
    xor     ecx, ecx
    call    t_fail              ; got = 1 (moved instead of in-place)
t7_3a:
    mov     eax, 0
    call    get_off
    mov     ecx, pool_base
    add     ecx, eax
    add     ecx, 8
    cmp     byte ptr [ecx], 60  ; payload kept in place
    je      t7_3b
    movzx   eax, byte ptr [ecx] ; got = payload byte (ECX still the address)
    mov     ebx, 3
    mov     ecx, 60             ; expected
    call    t_fail
t7_3b:
    mov     ecx, 1200
    call    mm_resize           ; 1212 > 1024: cross-order move
    cmp     eax, 1
    je      t7_3c
    mov     ebx, 3
    mov     ecx, 1
    call    t_fail              ; got = 0 (should have moved)
t7_3c:
    mov     eax, 0
    call    get_off
    mov     ecx, pool_base
    add     ecx, eax
    add     ecx, 8
    cmp     byte ptr [ecx], 60  ; payload copied to the new block
    je      t7_3d
    movzx   eax, byte ptr [ecx] ; got (ECX still the address)
    mov     ebx, 3
    mov     ecx, 60             ; expected
    call    t_fail
t7_3d:
    mov     eax, 0
    call    get_off
    mov     ecx, pool_base
    add     ecx, eax
    add     ecx, 8
    add     ecx, 600            ; first byte of the grown region
    cmp     byte ptr [ecx], 0   ; grown region zeroed
    je      t7_3e
    movzx   eax, byte ptr [ecx] ; got (ECX still the address)
    mov     ebx, 3
    xor     ecx, ecx            ; expected 0
    call    t_fail
t7_3e:
    mov     ebx, 0
    call    mm_free

    ; --- subtest 4: strategy switch ---
    mov     ecx, 100
    call    mm_alloc            ; one live handle
    mov     eax, STRAT_FF
    call    mm_setstrat
    jnc     t7_4a
    cmp     eax, E_STRATBUSY
    je      t7_4b
t7_4a:
    mov     ebx, 4
    mov     ecx, E_STRATBUSY
    call    t_fail              ; got = whatever mm_setstrat returned
t7_4b:
    mov     ebx, 0
    call    mm_free
    mov     eax, STRAT_FF
    call    mm_setstrat
    jnc     t7_4c
    mov     ebx, 4
    xor     ecx, ecx
    call    t_fail              ; got = error code
t7_4c:
    mov     ecx, 512
    call    mm_alloc            ; 528-byte block at 0
    mov     ebx, eax
    push    ebx                 ; hA
    mov     ecx, 768
    call    mm_alloc            ; 784-byte block at 528
    mov     ebx, eax
    push    ebx                 ; hB
    mov     ecx, 100
    call    mm_alloc            ; 112-byte block at 1312
    mov     ebx, eax
    push    ebx                 ; hC
    pop     ebx                 ; hC
    call    mm_free
    pop     ebx                 ; hB -> hole at 528 (784 bytes)
    call    mm_free
    mov     ecx, 64
    call    mm_alloc            ; need 5 granules: first fit into the hole
    push    eax
    call    get_off
    cmp     eax, 528
    je      t7_4d
    mov     ebx, 4
    mov     ecx, 528
    call    t_fail              ; got = allocated offset
t7_4d:
    call    mm_check
    push    eax
    call    p_dec
    pop     eax
    add     err_count, eax
    call    p_crlf
    pop     eax                 ; the 64-byte handle
    mov     ebx, eax
    mov     esi, OFFSET msg_t1d
    mov     ecx, 1
    call    puts
    call    mm_free
    pop     ebx                 ; hA
    call    mm_free
    mov     eax, STRAT_BD
    call    mm_setstrat
    jnc     t7_5
    mov     ebx, 4
    xor     ecx, ecx
    call    t_fail              ; got = error switching back to BD
t7_5:
    ; --- subtest 5: bench smoke under both strategies ---
    mov     ecx, 500
    call    bench_run
    test    eax, eax
    jz      t7_5a
    mov     ebx, 5
    xor     ecx, ecx
    call    t_fail              ; got = check errors (BD)
t7_5a:
    mov     eax, STRAT_FF
    call    mm_setstrat
    mov     ecx, 500
    call    bench_run
    test    eax, eax
    jz      t7_5b
    mov     ebx, 5
    xor     ecx, ecx
    call    t_fail              ; got = check errors (FF)
t7_5b:
    mov     eax, STRAT_BD
    call    mm_setstrat
t7_done:
    call    p_crlf

    ; ================= summary =================
    call    p_crlf
    cmp     dword ptr err_count, 0
    jne     summary_fail
    mov     esi, OFFSET msg_pass
    mov     ecx, msg_pass_len
    call    puts
    invoke  ExitProcess, 0
summary_fail:
    mov     esi, OFFSET msg_fail
    mov     ecx, msg_fail_len
    call    puts
    mov     eax, err_count
    call    p_dec
    call    p_crlf
    invoke  ExitProcess, 1

        END start
