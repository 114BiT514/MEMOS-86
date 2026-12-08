; =====================================================================
; MEMOS-86 - src/main.asm - M1 test driver (temporary)        [TASK M1-2]
; ---------------------------------------------------------------------
; Replaces the M0 bootstrap with the M1 acceptance transcript per
; ARCHITECTURE.md section 8:
;   T1: alloc 1024 x3            -> h=0/1/2, off=0/2048/4096
;   T2: free h=1; alloc 512      -> new block at off=2048 (split reuse)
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
live_cnt        DD 0
lv              DD 256 DUP(?)       ; live handle list (test driver only)
hexbuf          DB 8 DUP('0')
decbuf          DB 12 DUP(?)

msg_crlf        DB 0Dh, 0Ah
msg_0x          DB '0x'
msg_banner      DB 'MEMOS-86 M1 test driver', 0Dh, 0Ah
msg_banner_len  EQU $ - msg_banner
msg_t1          DB '[T1] alloc 1024 -> h='
msg_t1_len      EQU $ - msg_t1
msg_off         DB ' off=0x'
msg_off_len     EQU $ - msg_off
msg_t2free      DB '[T2] free h='
msg_t2free_len  EQU $ - msg_t2free
msg_t2a         DB '[T2] alloc 512 -> h='
msg_t2a_len     EQU $ - msg_t2a
msg_t3free      DB '[T3] free all', 0Dh, 0Ah
msg_t3free_len  EQU $ - msg_t3free
msg_larg        DB '[T3] largest=0x'
msg_larg_len    EQU $ - msg_larg
msg_free        DB ' freeram=0x'
msg_free_len    EQU $ - msg_free
msg_t4          DB '[T4] random 1000 rounds: alloc_ok='
msg_t4_len      EQU $ - msg_t4
msg_t4b         DB ' alloc_fail='
msg_t4b_len     EQU $ - msg_t4b
msg_t4c         DB ' freed='
msg_t4c_len     EQU $ - msg_t4c
msg_t4chk       DB '[T4] check_errors='
msg_t4chk_len   EQU $ - msg_t4chk
msg_t5          DB '[T5] after free-all: largest=0x'
msg_t5_len      EQU $ - msg_t5
msg_chk         DB ' check_errors='
msg_chk_len     EQU $ - msg_chk
msg_pass        DB 'M1 RESULT: PASS', 0Dh, 0Ah
msg_pass_len    EQU $ - msg_pass
msg_fail        DB 'M1 RESULT: FAIL errors='
msg_fail_len    EQU $ - msg_fail
msg_mmifail     DB 'mm_init FAILED', 0Dh, 0Ah
msg_mmifail_len EQU $ - msg_mmifail
msg_afail       DB ' ALLOC-FAIL'
msg_afail_len   EQU $ - msg_afail
msg_offmis      DB ' OFF-MISMATCH'
msg_offmis_len  EQU $ - msg_offmis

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
    push    eax
    mov     al, 'F'
    call    p_hex
    pop     eax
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
    mov     esi, OFFSET msg_t1
    mov     ecx, msg_t1_len
    call    puts
    xor     ebx, ebx            ; i = 0
t1_loop:
    cmp     ebx, 3
    jae     t2_free1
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
    call    p_crlf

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
    mov     esi, OFFSET msg_t4
    mov     ebx, OFFSET handles
    xor     ecx, ecx
    mov     ecx, msg_t4_len
    call    puts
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
