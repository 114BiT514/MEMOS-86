; =====================================================================
; src/ui_shell.asm - command parser + dispatch (L4)           [TASK M4-2]
; ---------------------------------------------------------------------
; shell_main runs the interactive console loop (ROW_CON area via the
; s_con* primitives) or, when stdin is redirected, a batch loop that
; assembles command lines from the pipe. All 21 commands of section
; 4.8 are dispatched (M5 adds resize/defrag/strategy/bench).
; ---------------------------------------------------------------------
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

EXTERN  hstdin:DWORD, g_isconsole:DWORD, written:DWORD, con_row:DWORD
EXTERN  s_print:PROC, s_dec:PROC, s_hex:PROC, s_crlf:PROC
EXTERN  s_conputs:PROC, s_condec:PROC, s_connl:PROC, s_conprompt:PROC
EXTERN  s_conhome:PROC, s_consync:PROC, s_cls:PROC, s_getline:PROC
EXTERN  s_conscroll:PROC, s_confresh:PROC
EXTERN  s_wait:PROC, s_atou:PROC
EXTERN  mm_alloc:PROC, mm_free:PROC, mm_ffree:PROC, mm_resize:PROC
EXTERN  mm_defrag:PROC, mm_setstrat:PROC, bench_run:PROC, bfrag:PROC
EXTERN  mm_lock:PROC, mm_unlock:PROC, mm_check:PROC, mm_leaks:PROC
EXTERN  mm_largest:PROC, mm_freeram:PROC, h_valid:PROC
EXTERN  handles:BYTE, pool_base:DWORD, chk_log:BYTE, leak_buf:BYTE
EXTERN  strategy:DWORD
EXTERN  s_alloc:DWORD, s_free:DWORD, s_fail:DWORD, s_corrupt:DWORD
EXTERN  s_moved:DWORD, s_use:DWORD, s_peak:DWORD, s_req:DWORD
EXTERN  view_map:PROC

PUBLIC  shell_main

.DATA
argc            DD ?
argv            DD 4 DUP(?)
argvl           DD 4 DUP(?)
inbuf           DB 64 DUP(?)
quitflag        DD ?
eofquit         DD ?
bbuf            DB 256 DUP(?)       ; batch line assembler
blen            DD ?
bpos            DD ?
du_len          DD ?                ; dump length scratch
tval            DD ?                ; fill byte value scratch
st_free         DD ?
st_large        DD ?
st_frag         DD ?
st_hnd          DD ?
t3_h            DD ?                ; demo: handle of the newest allocation
d_hx2           DB 2 DUP('0')       ; dump byte scratch (two ASCII nibbles)

msg_prompt2     DB '> '             ; unused placeholder (prompt in sys_util)
msg_unk         DB 'unknown command - type help',0Ah
msg_unk_len     EQU $ - msg_unk
msg_badnum      DB 'invalid number',0Ah
msg_badnum_len  EQU $ - msg_badnum
msg_autod       DB 'auto-defrag moved='
msg_autod_len   EQU $ - msg_autod
msg_rsok1       DB 'resize ok (in-place)',0Ah
msg_rsok1_len   EQU $ - msg_rsok1
msg_rsok2       DB 'resize ok (moved)',0Ah
msg_rsok2_len   EQU $ - msg_rsok2
msg_stratbd     DB 'strategy=BD',0Ah
msg_stratbd_len EQU $ - msg_stratbd
msg_stratff     DB 'strategy=FF',0Ah
msg_stratff_len EQU $ - msg_stratff
msg_us_strat    DB 'usage: strategy <bd|ff>',0Ah
msg_us_strat_l  EQU $ - msg_us_strat
msg_strbad      DB 'unknown strategy (use bd or ff)',0Ah
msg_strbad_len  EQU $ - msg_strbad
msg_us_bench    DB 'usage: bench [ops]',0Ah
msg_us_bench_l  EQU $ - msg_us_bench
msg_dfropen     DB 'defrag: moved='
msg_dfropen_len EQU $ - msg_dfropen
msg_dfr2        DB ' largest+='
msg_dfr2_len    EQU $ - msg_dfr2
as_size         DD ?                ; alloc retry scratch
msg_allocok     DB 'alloc -> h='
msg_allocok_len EQU $ - msg_allocok
msg_allocf      DB 'alloc failed: '
msg_allocf_len  EQU $ - msg_allocf
msg_freeok      DB 'free ok',0Ah
msg_freeok_len  EQU $ - msg_freeok
msg_freedn      DB 'free failed: '
msg_freedn_len  EQU $ - msg_freedn
msg_ffok        DB 'ffree ok (s_corrupt counted)',0Ah
msg_ffok_len    EQU $ - msg_ffok
msg_ffdn        DB 'ffree failed: '
msg_ffdn_len    EQU $ - msg_ffdn
msg_lockok      DB 'lock ok',0Ah
msg_lockok_len  EQU $ - msg_lockok
msg_lockdn      DB 'lock failed: '
msg_lockdn_len  EQU $ - msg_lockdn
msg_unlok       DB 'unlock ok',0Ah
msg_unlok_len   EQU $ - msg_unlok
msg_unldn       DB 'unlock failed: '
msg_unldn_len   EQU $ - msg_unldn
msg_us_alloc    DB 'usage: alloc <size>',0Ah
msg_us_alloc_l  EQU $ - msg_us_alloc
msg_us_free     DB 'usage: free <h>',0Ah
msg_us_free_l   EQU $ - msg_us_free
msg_us_ff       DB 'usage: ffree <h>',0Ah
msg_us_ff_l     EQU $ - msg_us_ff
msg_us_lock     DB 'usage: lock <h>',0Ah
msg_us_lock_l   EQU $ - msg_us_lock
msg_us_unl      DB 'usage: unlock <h>',0Ah
msg_us_unl_l    EQU $ - msg_us_unl
msg_us_rs       DB 'usage: resize <h> <size>',0Ah
msg_us_rs_l     EQU $ - msg_us_rs
msg_us_fill     DB 'usage: fill <h> <byte>',0Ah
msg_us_fill_l   EQU $ - msg_us_fill
msg_us_dump     DB 'usage: dump <h> [len]',0Ah
msg_us_dump_l   EQU $ - msg_us_dump
msg_us_cor      DB 'usage: corrupt <h>',0Ah
msg_us_cor_l    EQU $ - msg_us_cor
msg_fillok      DB 'fill ok ('
msg_fillok_len  EQU $ - msg_fillok
msg_bytes       DB ' bytes)',0Ah
msg_bytes_len   EQU $ - msg_bytes
msg_dump0       DB 'dump:'
msg_dump0_len   EQU $ - msg_dump0
msg_sp          DB ' '
msg_smashed     DB 'tail canary smashed - run check',0Ah
msg_smashed_len EQU $ - msg_smashed
msg_chk0        DB 'check: '
msg_chk0_len    EQU $ - msg_chk0
msg_errs        DB ' error(s)',0Ah
msg_errs_len    EQU $ - msg_errs
msg_chkent      DB '  off='
msg_chkent_len  EQU $ - msg_chkent
msg_h           DB ' h='
msg_h_len       EQU $ - msg_h
msg_kind        DB ' kind='
msg_kind_len    EQU $ - msg_kind
msg_par         DB ' ('
msg_par_len     EQU $ - msg_par
msg_k1          DB 'magic'
msg_k1_len      EQU $ - msg_k1
msg_k2          DB 'canary'
msg_k2_len      EQU $ - msg_k2
msg_k3          DB 'backref'
msg_k3_len      EQU $ - msg_k3
msg_k4          DB 'bitmap'
msg_k4_len      EQU $ - msg_k4
msg_kclose      DB ')',0Ah
msg_kclose_len  EQU $ - msg_kclose
msg_leaks0      DB 'leaks: '
msg_leaks0_len  EQU $ - msg_leaks0
msg_live        DB ' live handle(s)',0Ah
msg_live_len    EQU $ - msg_live
msg_lent        DB '  h='
msg_lent_len    EQU $ - msg_lent
msg_size        DB ' size='
msg_size_len    EQU $ - msg_size
msg_stats1      DB 'pool=1MB use='
msg_stats1_len  EQU $ - msg_stats1
msg_s2          DB ' free='
msg_s2_len      EQU $ - msg_s2
msg_s3          DB ' largest='
msg_s3_len      EQU $ - msg_s3
msg_s4          DB ' frag='
msg_s4_len      EQU $ - msg_s4
msg_pct         DB '%',0Ah
msg_pct_len     EQU $ - msg_pct
msg_stats2      DB 'handles='
msg_stats2_len  EQU $ - msg_stats2
msg_of256       DB '/256 peak='
msg_of256_len   EQU $ - msg_of256
msg_stats3      DB 'counters: alloc='
msg_stats3_len  EQU $ - msg_stats3
msg_cfree       DB ' free='
msg_cfree_len   EQU $ - msg_cfree
msg_cfail       DB ' fail='
msg_cfail_len   EQU $ - msg_cfail
msg_ccor        DB ' corrupt='
msg_ccor_len    EQU $ - msg_ccor
msg_cmoved      DB ' moved='
msg_cmoved_len  EQU $ - msg_cmoved
msg_creq        DB ' req='
msg_creq_len    EQU $ - msg_creq
msg_help    DB 'commands (args decimal, handles 0..255):',0Ah
    DB '  alloc <size>       free <h>        ffree <h>',0Ah
    DB '  lock <h>           unlock <h>      fill <h> <byte>',0Ah
    DB '  dump <h> [len]     corrupt <h>     check',0Ah
    DB '  leaks              map             stats',0Ah
    DB '  resize <h> <size>  defrag          strategy <bd|ff>',0Ah
    DB '  bench [ops]        demo            cls',0Ah
    DB '  about              quit',0Ah
msg_help_len    EQU $ - msg_help
msg_about   DB 'MEMOS-86 - experiment 2: memory manager design',0Ah
    DB '  IA-32 assembly, 1MB buddy pool, handle indirection,',0Ah
    DB '  canary guard, console memory map',0Ah
    DB '  build: M5 (reorg+FF+bench), core M1-M4',0Ah
msg_about_len   EQU $ - msg_about
msg_quit        DB 'bye',0Ah
msg_quit_len    EQU $ - msg_quit
msg_errp        DB 'error: '
msg_errp_len    EQU $ - msg_errp
msg_codep       DB ' (code '
msg_codep_len   EQU $ - msg_codep
msg_cpren       DB ')'
msg_cpren_len   EQU $ - msg_cpren
msg_dmneed      DB 'demo needs an empty heap - free everything first',0Ah
msg_dmneed_len  EQU $ - msg_dmneed
msg_dm1         DB '[demo] alloc 512 x8 -> h=0..7',0Ah
msg_dm1_len     EQU $ - msg_dm1
msg_dm2         DB '[demo] free h=1, h=3, h=6 (3 holes)',0Ah
msg_dm2_len     EQU $ - msg_dm2
msg_dm3         DB '[demo] alloc 1200 -> h='
msg_dm3_len     EQU $ - msg_dm3
msg_dm3a        DB ' at '
msg_dm3a_len    EQU $ - msg_dm3a
msg_dm3b        DB ' (heap tail - holes too small)',0Ah
msg_dm3b_len    EQU $ - msg_dm3b
msg_dm4         DB '[demo] defrag moved='
msg_dm4_len     EQU $ - msg_dm4
msg_dm4b        DB ' frag after='
msg_dm4b_len    EQU $ - msg_dm4b
msg_pct2        DB '%',0Ah
msg_pct2_len    EQU $ - msg_pct2
msg_dm5         DB '[demo] fill h=0 55h, dump:',0Ah
msg_dm5_len     EQU $ - msg_dm5
msg_dm6         DB '[demo] corrupt h=2, check, ffree h=2',0Ah
msg_dm6_len     EQU $ - msg_dm6
msg_dm7         DB '[demo] leaks + stats:',0Ah
msg_dm7_len     EQU $ - msg_dm7
msg_dm8         DB '[demo] done',0Ah
msg_dm8_len     EQU $ - msg_dm8

errtab      DD E_NOMEM
    DB 'out of memory',0
    DD E_BADHND
    DB 'invalid handle',0
    DD E_LOCKED
    DB 'block is locked',0
    DD E_CORRUPT
    DB 'heap corruption detected',0
    DD E_HNDFULL
    DB 'handle table full',0
    DD E_BADSIZE
    DB 'invalid size',0
    DD E_UNLOCKFLOW
    DB 'lock underflow',0
    DD E_STRATBUSY
    DB 'strategy busy',0
    DD E_DOSMEM
    DB 'no memory for pool',0
    DD 0FFFFFFFFh
    DB 'unknown error',0

cmd_tab     DB 'help',0
    DD  h_help
    DB 'about',0
    DD  h_about
    DB 'map',0
    DD  h_map
    DB 'stats',0
    DD  h_stats
    DB 'alloc',0
    DD  h_alloc
    DB 'free',0
    DD  h_free
    DB 'ffree',0
    DD  h_ffree
    DB 'lock',0
    DD  h_lock
    DB 'unlock',0
    DD  h_unlock
    DB 'resize',0
    DD  h_resize
    DB 'fill',0
    DD  h_fill
    DB 'dump',0
    DD  h_dump
    DB 'corrupt',0
    DD  h_corrupt
    DB 'check',0
    DD  h_check
    DB 'leaks',0
    DD  h_leaks
    DB 'defrag',0
    DD  h_defrag
    DB 'strategy',0
    DD  h_strategy
    DB 'bench',0
    DD  h_bench
    DB 'demo',0
    DD  h_demo
    DB 'cls',0
    DD  h_cls
    DB 'quit',0
    DD  h_quit
    DB 0
    DD  0

.CODE
; ---------------------------------------------------------------------
; shell_main - run the command loop until quit/EOF, then report leaks
; ---------------------------------------------------------------------
shell_main PROC
    push    ebx
    push    esi
    push    edi
    mov     quitflag, 0
    mov     eofquit, 0
    call    s_conhome
sm_loop:
    cmp     quitflag, 0
    jne     sm_bye
    cmp     g_isconsole, 0
    je      sm_batch
    ; keep the input line off the region's last row: the echoed Enter
    ; would otherwise push the whole view off-screen
    cmp     dword ptr con_row, CON_ROWS-1
    jb      sm_prompt
    call    s_conscroll
    mov     dword ptr con_row, CON_ROWS-2
sm_prompt:
    call    s_confresh
    call    s_conprompt
    mov     edi, OFFSET inbuf
    mov     ecx, 60
    call    s_getline           ; EAX = length
    mov     ebx, eax            ; EBX survives the s_con* calls below
    call    s_connl             ; tracking follows the echoed Enter
    mov     ecx, ebx
sm_exec:
    push    ecx
    call    parse               ; ECX = line length
    call    dispatch
    pop     ecx
    jmp     sm_loop
sm_batch:
    mov     edi, OFFSET inbuf
    call    batch_line          ; EAX = length or 0FFFFh = EOF
    cmp     eax, 0FFFFh
    je      sm_bye
    mov     ebx, eax            ; EBX survives s_conprompt/s_conputs/s_connl
    call    s_conprompt         ; "MEMOS> "
    mov     esi, OFFSET inbuf
    mov     ecx, ebx
    call    s_conputs           ; echo the command line
    call    s_connl
    mov     ecx, ebx
    jmp     sm_exec
sm_bye:
    call    h_leaks             ; final leak report (quit and EOF)
    mov     esi, OFFSET msg_quit
    mov     ecx, msg_quit_len
    call    s_conputs
    pop     edi
    pop     esi
    pop     ebx
    ret
shell_main ENDP

; ---------------------------------------------------------------------
; batch_line - assemble the next command line from redirected stdin
; out: EAX = length (line copied to inbuf) or 0FFFFh at EOF
; clobbers: EAX, ECX, EDX, ESI, EDI
; ---------------------------------------------------------------------
batch_line PROC
    push    ebx
    push    esi
    push    edi
bl_feed:
    mov     esi, bpos
bl_scan:
    cmp     esi, blen
    jae     bl_read
    cmp     byte ptr bbuf[esi], 0Ah
    je      bl_have
    inc     esi
    jmp     bl_scan
bl_have:
    mov     edi, OFFSET inbuf
    mov     edx, bpos
    xor     ecx, ecx            ; output length
bl_copy:
    cmp     edx, esi
    jae     bl_done
    mov     al, bbuf[edx]
    cmp     al, 0Dh
    je      bl_skip
    mov     [edi], al
    inc     edi
    inc     ecx
bl_skip:
    inc     edx
    jmp     bl_copy
bl_done:
    inc     esi                 ; past the LF
    mov     bpos, esi
    mov     eax, ecx
    jmp     bl_ret
bl_read:
    ; compact the leftover bytes to the front of bbuf:
    mov     ecx, blen
    sub     ecx, bpos
    mov     ebx, ecx
    mov     esi, OFFSET bbuf
    add     esi, bpos
    mov     edi, OFFSET bbuf
    cld
    rep     movsb
    mov     blen, ebx
    mov     bpos, 0
    ; read one more chunk:
    mov     edx, OFFSET bbuf
    add     edx, blen
    mov     ecx, 256
    sub     ecx, blen
    invoke  ReadFile, hstdin, edx, ecx, OFFSET written, 0
    test    eax, eax
    jz      bl_eof
    cmp     dword ptr written, 0
    je      bl_eof
    mov     eax, written
    add     blen, eax
    jmp     bl_feed
bl_eof:
    cmp     dword ptr blen, 0    ; leftover without a trailing LF?
    je      bl_eof0
    mov     esi, OFFSET bbuf
    mov     edi, OFFSET inbuf
    mov     ecx, blen
    push    ecx
bl_fl:
    mov     al, [esi]
    cmp     al, 0Dh
    je      bl_fl2
    cmp     al, 0Ah
    je      bl_fl2
    mov     [edi], al
    inc     edi
bl_fl2:
    inc     esi
    loop    bl_fl
    pop     eax                 ; length
    mov     blen, 0
    mov     bpos, 0
    jmp     bl_ret
bl_eof0:
    mov     eax, 0FFFFh
bl_ret:
    pop     edi
    pop     esi
    pop     ebx
    ret
batch_line ENDP

; ---------------------------------------------------------------------
; parse - split inbuf into up to 4 space-separated tokens
; in:  ECX = line length
; ---------------------------------------------------------------------
parse PROC
    push    esi
    push    edi
    push    ebx
    push    ecx
    mov     dword ptr argc, 0
    mov     esi, OFFSET inbuf
    mov     ebx, ecx            ; total length
    xor     edi, edi            ; index
pa_loop:
    cmp     edi, ebx
    jae     pa_done
    cmp     byte ptr inbuf[edi], ' '
    je      pa_skip
    mov     eax, argc
    cmp     eax, 4
    jae     pa_done             ; ignore extra tokens
    mov     edx, OFFSET inbuf
    add     edx, edi
    mov     argv[eax*4], edx
    xor     ecx, ecx            ; token length
pa_tok:
    cmp     edi, ebx
    jae     pa_tokend
    mov     al, inbuf[edi]
    cmp     al, ' '
    je      pa_tokend
    inc     edi
    inc     ecx
    jmp     pa_tok
pa_tokend:
    mov     eax, argc
    mov     argvl[eax*4], ecx
    inc     argc
    jmp     pa_loop
pa_skip:
    inc     edi
    jmp     pa_loop
pa_done:
    pop     ecx
    pop     ebx
    pop     edi
    pop     esi
    ret
parse ENDP

; ---------------------------------------------------------------------
; dispatch - match argv[0] against the command table and call it
; ---------------------------------------------------------------------
dispatch PROC
    push    ebx
    push    esi
    cmp     dword ptr argc, 0
    je      dp_ret              ; empty line: nothing to do
    mov     esi, OFFSET cmd_tab
dp_loop:
    cmp     byte ptr [esi], 0
    je      dp_unknown
    mov     edi, argv[0]
    mov     ecx, argvl[0]
    xor     ebx, ebx            ; byte index
dp_cmp:
    mov     al, [esi+ebx]
    test    al, al              ; end of the table name
    jz      dp_lenchk
    cmp     ebx, ecx
    jae     dp_nomatch          ; input token is shorter
    mov     ah, [edi+ebx]
    cmp     al, ah
    jne     dp_nomatch
    inc     ebx
    jmp     dp_cmp
dp_lenchk:
    cmp     ebx, ecx            ; input must end exactly here
    je      dp_hit
dp_nomatch:
    ; advance past name (through its NUL) + handler dword:
dp_adv:
    mov     al, [esi]
    inc     esi
    test    al, al
    jnz     dp_adv
    add     esi, 4
    jmp     dp_loop
dp_hit:
    mov     eax, [esi+ebx+1]    ; handler pointer (past name + NUL)
    call    eax
dp_ret:
    pop     esi
    pop     ebx
    ret
dp_unknown:
    mov     esi, OFFSET msg_unk
    mov     ecx, msg_unk_len
    call    s_conputs
    jmp     dp_ret
dispatch ENDP

; ---------------------------------------------------------------------
; err_report - print "error: <text> (code N)"; preserves EAX
; in:  EAX = error code
; ---------------------------------------------------------------------
err_report PROC
    push    ebx
    push    esi
    push    edi
    mov     ebx, eax
    mov     esi, OFFSET msg_errp
    mov     ecx, msg_errp_len
    call    s_conputs
    mov     esi, OFFSET errtab
er_scan:
    mov     eax, [esi]
    cmp     eax, 0FFFFFFFFh
    je      er_found
    cmp     eax, ebx
    je      er_found
    add     esi, 4
er_adv:
    inc     esi
    cmp     byte ptr [esi], 0
    jne     er_adv
    inc     esi
    jmp     er_scan
er_found:
    add     esi, 4              ; text starts after the code dword
    mov     edi, esi
er_len:
    cmp     byte ptr [esi], 0
    je      er_prt
    inc     esi
    jmp     er_len
er_prt:
    mov     ecx, esi
    sub     ecx, edi
    mov     esi, edi
    call    s_conputs
    mov     esi, OFFSET msg_codep
    mov     ecx, msg_codep_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    mov     esi, OFFSET msg_cpren
    mov     ecx, 1
    call    s_conputs
    pop     edi
    pop     esi
    pop     ebx
    ret
err_report ENDP

; ---------------------------------------------------------------------
; small helpers
; ---------------------------------------------------------------------
maybe_view PROC                 ; re-render the map (console mode only)
    cmp     g_isconsole, 0
    je      mv_ret
    call    view_map
mv_ret:
    ret
maybe_view ENDP

dwait PROC                      ; pause between demo steps (console only)
    cmp     g_isconsole, 0
    je      dw_ret
    mov     ecx, 1200
    call    s_wait
dw_ret:
    ret
dwait ENDP

; geth - parse argv[4] as a handle -> EBX; CF=1 on bad number/argc
geth PROC
    cmp     dword ptr argc, 2
    jb      gh_bad
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    call    s_atou
    jc      gh_bad
    mov     ebx, eax
    clc
    ret
gh_bad:
    stc
    ret
geth ENDP

; dump_bytes - hex dump EBX = handle payload, ECX = requested length
dump_bytes PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    push    ecx                 ; [esp] = requested length
    call    h_valid             ; EDX=off, ECX=size, AL=order
    jnc     db_v
    call    err_report          ; EAX = E_BADHND
    add     esp, 4
    jmp     db_ret
db_v:
    mov     eax, [esp]          ; requested length
    cmp     eax, ecx
    jbe     db_c1
    mov     eax, ecx            ; clamp to the payload size
db_c1:
    mov     [esp], eax
    mov     ebx, pool_base
    add     ebx, edx
    add     ebx, 8              ; EBX = payload base (EBX survives s_con*)
    xor     ebp, ebp            ; byte index
db_loop:
    cmp     ebp, [esp]
    jae     db_done
    mov     eax, ebx
    add     eax, ebp
    mov     al, [eax]
    mov     edi, OFFSET d_hx2   ; convert to two ASCII nibbles
    mov     cl, al
    shr     cl, 4
    call    db_nib
    mov     cl, [ebx+ebp]
    and     cl, 0Fh
    call    db_nib
    mov     esi, OFFSET d_hx2
    mov     ecx, 2
    call    s_conputs
    mov     esi, OFFSET msg_sp
    mov     ecx, 1
    call    s_conputs
    inc     ebp
    test    ebp, 0Fh
    jnz     db_loop
    call    s_connl
    jmp     db_loop
db_done:
    test    ebp, 0Fh
    jz      db_r
    call    s_connl
db_r:
    add     esp, 4              ; discard the length slot
db_ret:
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret
db_nib:                             ; CL = nibble -> [edi] = ascii, edi++
    mov     al, cl
    add     al, '0'
    cmp     al, '9'
    jbe     db_n1
    add     al, 7
db_n1:
    mov     [edi], al
    inc     edi
    ret
dump_bytes ENDP

; ---------------------------------------------------------------------
; command handlers
; ---------------------------------------------------------------------
h_help PROC
    mov     esi, OFFSET msg_help
    mov     ecx, msg_help_len
    call    s_conputs
    ret
h_help ENDP

h_about PROC
    mov     esi, OFFSET msg_about
    mov     ecx, msg_about_len
    call    s_conputs
    ret
h_about ENDP

h_map PROC
    call    view_map
    ret
h_map ENDP

h_cls PROC
    call    s_cls
    call    s_conhome
    call    view_map
    ret
h_cls ENDP

h_quit PROC
    mov     quitflag, 1
    ret
h_quit ENDP

h_stats PROC
    call    mm_freeram
    mov     st_free, eax
    call    mm_largest
    mov     st_large, eax
    call    mm_leaks
    mov     st_hnd, eax
    ; frag = (free - largest) * 100 / free, 0 when free == 0
    mov     eax, st_free
    sub     eax, st_large
    imul    eax, eax, 100
    cmp     dword ptr st_free, 0
    je      st_z
    xor     edx, edx
    div     dword ptr st_free
    jmp     st_p
st_z:
    xor     eax, eax
st_p:
    mov     st_frag, eax
    mov     esi, OFFSET msg_stats1
    mov     ecx, msg_stats1_len
    call    s_conputs
    mov     eax, s_use
    call    s_condec
    mov     esi, OFFSET msg_s2
    mov     ecx, msg_s2_len
    call    s_conputs
    mov     eax, st_free
    call    s_condec
    mov     esi, OFFSET msg_s3
    mov     ecx, msg_s3_len
    call    s_conputs
    mov     eax, st_large
    call    s_condec
    mov     esi, OFFSET msg_s4
    mov     ecx, msg_s4_len
    call    s_conputs
    mov     eax, st_frag
    call    s_condec
    mov     esi, OFFSET msg_pct
    mov     ecx, msg_pct_len
    call    s_conputs
    mov     esi, OFFSET msg_stats2
    mov     ecx, msg_stats2_len
    call    s_conputs
    mov     eax, st_hnd
    call    s_condec
    mov     esi, OFFSET msg_of256
    mov     ecx, msg_of256_len
    call    s_conputs
    mov     eax, s_peak
    call    s_condec
    call    s_connl
    mov     esi, OFFSET msg_stats3
    mov     ecx, msg_stats3_len
    call    s_conputs
    mov     eax, s_alloc
    call    s_condec
    mov     esi, OFFSET msg_cfree
    mov     ecx, msg_cfree_len
    call    s_conputs
    mov     eax, s_free
    call    s_condec
    mov     esi, OFFSET msg_cfail
    mov     ecx, msg_cfail_len
    call    s_conputs
    mov     eax, s_fail
    call    s_condec
    mov     esi, OFFSET msg_ccor
    mov     ecx, msg_ccor_len
    call    s_conputs
    mov     eax, s_corrupt
    call    s_condec
    mov     esi, OFFSET msg_cmoved
    mov     ecx, msg_cmoved_len
    call    s_conputs
    mov     eax, s_moved
    call    s_condec
    mov     esi, OFFSET msg_creq
    mov     ecx, msg_creq_len
    call    s_conputs
    mov     eax, s_req
    call    s_condec
    call    s_connl
    ret
h_stats ENDP

h_alloc PROC
    cmp     dword ptr argc, 2
    jne     ha_u
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    call    s_atou
    jc      ha_bad
    mov     as_size, eax
    mov     ecx, eax
    call    mm_alloc
    jnc     ha_ok
    call    err_report          ; preserves EAX
    cmp     eax, E_NOMEM
    jne     ha_ret
    ; auto-defrag retry (section 4.8):
    call    mm_defrag
    mov     esi, OFFSET msg_autod
    mov     ecx, msg_autod_len
    call    s_conputs
    call    s_condec
    call    s_connl
    mov     ecx, as_size
    call    mm_alloc
    jnc     ha_ok
    call    err_report
    jmp     ha_ret
ha_ok:
    mov     ebx, eax            ; handle
    mov     esi, OFFSET msg_allocok
    mov     ecx, msg_allocok_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    call    s_connl
    call    maybe_view
    jmp     ha_ret
ha_bad:
    mov     esi, OFFSET msg_badnum
    mov     ecx, msg_badnum_len
    call    s_conputs
    jmp     ha_ret
ha_u:
    mov     esi, OFFSET msg_us_alloc
    mov     ecx, msg_us_alloc_l
    call    s_conputs
ha_ret:
    ret
h_alloc ENDP

h_free PROC
    call    geth
    jc      hf_u
    mov     ebx, eax
    call    mm_free
    jnc     hf_ok
    call    err_report
    jmp     hf_ret
hf_ok:
    mov     esi, OFFSET msg_freeok
    mov     ecx, msg_freeok_len
    call    s_conputs
    call    maybe_view
    jmp     hf_ret
hf_u:
    mov     esi, OFFSET msg_us_free
    mov     ecx, msg_us_free_l
    call    s_conputs
hf_ret:
    ret
h_free ENDP

h_ffree PROC
    call    geth
    jc      hf_u2
    mov     ebx, eax
    call    mm_ffree
    jnc     hf_ok2
    call    err_report
    jmp     hf_ret2
hf_ok2:
    mov     esi, OFFSET msg_ffok
    mov     ecx, msg_ffok_len
    call    s_conputs
    call    maybe_view
    jmp     hf_ret2
hf_u2:
    mov     esi, OFFSET msg_us_ff
    mov     ecx, msg_us_ff_l
    call    s_conputs
hf_ret2:
    ret
h_ffree ENDP

h_lock PROC
    call    geth
    jc      hf_u3
    mov     ebx, eax
    call    mm_lock
    jnc     hf_ok3
    call    err_report
    jmp     hf_ret3
hf_ok3:
    mov     esi, OFFSET msg_lockok
    mov     ecx, msg_lockok_len
    call    s_conputs
    call    maybe_view
    jmp     hf_ret3
hf_u3:
    mov     esi, OFFSET msg_us_lock
    mov     ecx, msg_us_lock_l
    call    s_conputs
hf_ret3:
    ret
h_lock ENDP

h_unlock PROC
    call    geth
    jc      hf_u4
    mov     ebx, eax
    call    mm_unlock
    jnc     hf_ok4
    call    err_report
    jmp     hf_ret4
hf_ok4:
    mov     esi, OFFSET msg_unlok
    mov     ecx, msg_unlok_len
    call    s_conputs
    call    maybe_view
    jmp     hf_ret4
hf_u4:
    mov     esi, OFFSET msg_us_unl
    mov     ecx, msg_us_unl_l
    call    s_conputs
hf_ret4:
    ret
h_unlock ENDP

h_resize PROC
    cmp     dword ptr argc, 3
    jne     rs_u
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    call    s_atou
    jc      rs_bad
    mov     ebx, eax            ; handle
    mov     esi, argv[8]
    mov     ecx, argvl[8]
    call    s_atou
    jc      rs_bad
    mov     ecx, eax            ; new size
    call    mm_resize
    jnc     rs_ok
    call    err_report
    jmp     rs_ret
rs_ok:
    mov     esi, OFFSET msg_rsok1
    mov     ecx, msg_rsok1_len
    cmp     eax, 1
    jne     rs_p
    mov     esi, OFFSET msg_rsok2
    mov     ecx, msg_rsok2_len
rs_p:
    call    s_conputs
    call    maybe_view
    jmp     rs_ret
rs_bad:
    mov     esi, OFFSET msg_badnum
    mov     ecx, msg_badnum_len
    call    s_conputs
    jmp     rs_ret
rs_u:
    mov     esi, OFFSET msg_us_rs
    mov     ecx, msg_us_rs_l
    call    s_conputs
rs_ret:
    ret
h_resize ENDP

h_defrag PROC
    call    mm_defrag           ; EAX = moved, EDX = largest delta
    mov     ebx, eax            ; both survive the s_con* calls
    mov     edi, edx
    mov     esi, OFFSET msg_dfropen
    mov     ecx, msg_dfropen_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    mov     esi, OFFSET msg_dfr2
    mov     ecx, msg_dfr2_len
    call    s_conputs
    mov     eax, edi
    call    s_condec
    call    s_connl
    call    maybe_view
    ret
h_defrag ENDP

h_strategy PROC
    cmp     dword ptr argc, 2
    jne     st_u
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    cmp     ecx, 2
    jne     st_bad
    mov     ax, word ptr [esi]
    cmp     ax, 6462h           ; 'bd'
    je      st_bd
    cmp     ax, 6666h           ; 'ff'
    je      st_ff
st_bad:
    mov     esi, OFFSET msg_strbad
    mov     ecx, msg_strbad_len
    call    s_conputs
    jmp     st_ret
st_bd:
    xor     eax, eax
    jmp     st_go
st_ff:
    mov     eax, STRAT_FF
st_go:
    call    mm_setstrat
    jnc     st_ok
    call    err_report
    jmp     st_ret
st_ok:
    mov     eax, strategy
    cmp     eax, STRAT_FF
    je      st_pff
    mov     esi, OFFSET msg_stratbd
    jmp     st_pp
st_pff:
    mov     esi, OFFSET msg_stratff
st_pp:
    mov     ecx, msg_stratbd_len
    call    s_conputs
    call    maybe_view
st_ret:
    ret
st_u:
    mov     esi, OFFSET msg_us_strat
    mov     ecx, msg_us_strat_l
    call    s_conputs
    jmp     st_ret
h_strategy ENDP

h_bench PROC
    mov     ecx, 10000          ; default
    cmp     dword ptr argc, 2
    jb      bn_go
    ja      bn_u
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    push    esi
    push    ecx
    mov     esi, OFFSET msg_dump0
    mov     ecx, msg_dump0_len
    call    s_conputs
    mov     esi, OFFSET msg_h
    mov     ecx, msg_h_len
    call    s_conputs
    mov     eax, [esp+4]
    call    s_hex
    mov     esi, OFFSET msg_size
    mov     ecx, msg_size_len
    call    s_conputs
    mov     eax, [esp]
    call    s_condec
    call    s_connl
    pop     ecx
    pop     esi
    call    s_atou
    push    eax
    mov     esi, OFFSET msg_h
    mov     ecx, msg_h_len
    call    s_conputs
    pop     eax
    push    eax
    call    s_condec
    call    s_connl
    pop     eax
    jc      bn_bad
    mov     ecx, eax            ; s_atou zeroes ECX - reload the op count
    jmp     bn_go
bn_go:
    jecxz   bn_bad
    call    bench_run
    jnc     bn_ret
    call    err_report
    jmp     bn_ret
bn_bad:
    mov     esi, OFFSET msg_badnum
    mov     ecx, msg_badnum_len
    call    s_conputs
    jmp     bn_ret
bn_u:
    mov     esi, OFFSET msg_us_bench
    mov     ecx, msg_us_bench_l
    call    s_conputs
bn_ret:
    ret
h_bench ENDP

h_fill PROC
    cmp     dword ptr argc, 3
    jne     fi_u
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    call    s_atou
    jc      fi_bad
    mov     ebx, eax            ; handle
    mov     esi, argv[8]
    mov     ecx, argvl[8]
    call    s_atou
    jc      fi_bad
    mov     tval, eax           ; byte value
    call    h_valid             ; EDX=off, ECX=size, AL=order
    jnc     fi_v
    call    err_report
    jmp     fi_ret
fi_v:
    mov     edi, pool_base
    add     edi, edx
    add     edi, 8              ; payload start
    mov     al, byte ptr tval
    push    ecx                 ; size (rep stosb drives ECX to zero)
    cld
    rep     stosb
    pop     ebx                 ; size (s_conputs below clobbers EAX)
    mov     esi, OFFSET msg_fillok
    mov     ecx, msg_fillok_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    mov     esi, OFFSET msg_bytes
    mov     ecx, msg_bytes_len
    call    s_conputs
    jmp     fi_ret
fi_bad:
    mov     esi, OFFSET msg_badnum
    mov     ecx, msg_badnum_len
    call    s_conputs
    jmp     fi_ret
fi_u:
    mov     esi, OFFSET msg_us_fill
    mov     ecx, msg_us_fill_l
    call    s_conputs
fi_ret:
    ret
h_fill ENDP

h_dump PROC
    cmp     dword ptr argc, 2
    jb      du_u
    mov     dword ptr du_len, 16    ; default length
    cmp     dword ptr argc, 3
    jb      du_p
    mov     esi, argv[8]
    mov     ecx, argvl[8]
    call    s_atou
    jc      du_bad
    mov     du_len, eax
du_p:
    mov     esi, argv[4]
    mov     ecx, argvl[4]
    call    s_atou
    jc      du_bad
    mov     ebx, eax            ; handle
    mov     esi, OFFSET msg_dump0
    mov     ecx, msg_dump0_len
    call    s_conputs
    call    s_connl
    mov     ecx, du_len
    call    dump_bytes          ; EBX = handle, ECX = length
    jmp     du_ret
du_bad:
    mov     esi, OFFSET msg_badnum
    mov     ecx, msg_badnum_len
    call    s_conputs
    jmp     du_ret
du_u:
    mov     esi, OFFSET msg_us_dump
    mov     ecx, msg_us_dump_l
    call    s_conputs
du_ret:
    ret
h_dump ENDP

h_corrupt PROC
    call    geth
    jc      co_u
    mov     ebx, eax
    call    h_valid             ; EDX=off, ECX=size
    jnc     co_v
    call    err_report
    jmp     co_ret
co_v:
    mov     eax, pool_base
    add     eax, edx
    add     eax, 8
    add     eax, ecx            ; tail position
    mov     dword ptr [eax], 5A5A5A5Ah
    mov     esi, OFFSET msg_smashed
    mov     ecx, msg_smashed_len
    call    s_conputs
    call    maybe_view
    jmp     co_ret
co_u:
    mov     esi, OFFSET msg_us_cor
    mov     ecx, msg_us_cor_l
    call    s_conputs
co_ret:
    ret
h_corrupt ENDP

h_check PROC
    push    ebp
    call    mm_check
    mov     ebx, eax            ; error count
    mov     esi, OFFSET msg_chk0
    mov     ecx, msg_chk0_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    mov     esi, OFFSET msg_errs
    mov     ecx, msg_errs_len
    call    s_conputs
    test    ebx, ebx
    jz      hc_ret
    xor     edi, edi            ; entry index
hc_loop:
    cmp     edi, ebx
    jae     hc_ret
    cmp     edi, 8
    jae     hc_ret              ; chk_log holds at most 8
    mov     eax, edi
    imul    eax, eax, 12
    add     eax, OFFSET chk_log
    mov     ebp, eax            ; entry pointer (survives the s_con* calls)
    mov     esi, OFFSET msg_chkent
    mov     ecx, msg_chkent_len
    call    s_conputs
    mov     eax, [ebp]          ; off
    call    s_hex
    mov     esi, OFFSET msg_h
    mov     ecx, msg_h_len
    call    s_conputs
    mov     eax, [ebp+4]        ; handle
    call    s_condec
    mov     esi, OFFSET msg_kind
    mov     ecx, msg_kind_len
    call    s_conputs
    mov     eax, [ebp+8]        ; kind
    call    s_condec
    mov     esi, OFFSET msg_par
    mov     ecx, msg_par_len
    call    s_conputs
    mov     eax, [ebp+8]        ; reload kind (EAX was clobbered)
    cmp     eax, 1
    jne     hc_k2
    mov     esi, OFFSET msg_k1
    mov     ecx, msg_k1_len
    call    s_conputs
    jmp     hc_kn
hc_k2:
    cmp     eax, 2
    jne     hc_k3
    mov     esi, OFFSET msg_k2
    mov     ecx, msg_k2_len
    call    s_conputs
    jmp     hc_kn
hc_k3:
    cmp     eax, 3
    jne     hc_k4
    mov     esi, OFFSET msg_k3
    mov     ecx, msg_k3_len
    call    s_conputs
    jmp     hc_kn
hc_k4:
    mov     esi, OFFSET msg_k4
    mov     ecx, msg_k4_len
    call    s_conputs
hc_kn:
    mov     esi, OFFSET msg_kclose
    mov     ecx, msg_kclose_len
    call    s_conputs
    inc     edi
    jmp     hc_loop
hc_ret:
    pop     ebp
    ret
h_check ENDP

h_leaks PROC
    push    ebp
    call    mm_leaks
    mov     ebx, eax            ; live count
    mov     esi, OFFSET msg_leaks0
    mov     ecx, msg_leaks0_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    mov     esi, OFFSET msg_live
    mov     ecx, msg_live_len
    call    s_conputs
    xor     edi, edi            ; entry index
hl_loop:
    cmp     edi, ebx
    jae     hl_ret
    cmp     edi, 16
    jae     hl_ret              ; leak_buf holds at most 16
    mov     eax, edi
    imul    eax, eax, 8
    add     eax, OFFSET leak_buf
    mov     ebp, eax            ; entry pointer (survives the s_con* calls)
    mov     esi, OFFSET msg_lent
    mov     ecx, msg_lent_len
    call    s_conputs
    mov     eax, [ebp]          ; h
    call    s_condec
    mov     esi, OFFSET msg_size
    mov     ecx, msg_size_len
    call    s_conputs
    mov     eax, [ebp+4]        ; size
    call    s_condec
    call    s_connl
    inc     edi
    jmp     hl_loop
hl_ret:
    pop     ebp
    ret
h_leaks ENDP

h_demo PROC
    call    mm_leaks
    test    eax, eax
    jz      dm_go
    mov     esi, OFFSET msg_dmneed
    mov     ecx, msg_dmneed_len
    call    s_conputs
    ret
dm_go:
    call    s_cls
    call    s_conhome
    call    view_map
    mov     esi, OFFSET msg_dm1
    mov     ecx, msg_dm1_len
    call    s_conputs
    xor     ebx, ebx            ; 8 allocations of 512 bytes
dm_a8:
    mov     ecx, 512
    call    mm_alloc
    inc     ebx
    cmp     ebx, 8
    jb      dm_a8
    call    view_map
    call    dwait
    mov     esi, OFFSET msg_dm2
    mov     ecx, msg_dm2_len
    call    s_conputs
    mov     ebx, 1
    call    mm_free
    mov     ebx, 3
    call    mm_free
    mov     ebx, 6
    call    mm_free
    call    view_map
    call    dwait
    mov     ecx, 1200
    call    mm_alloc
    mov     t3_h, eax           ; stash the handle (survives every call below)
    mov     esi, OFFSET msg_dm3
    mov     ecx, msg_dm3_len
    call    s_conputs
    mov     eax, t3_h
    call    s_condec
    mov     esi, OFFSET msg_dm3a
    mov     ecx, msg_dm3a_len
    call    s_conputs
    mov     eax, t3_h
    shl     eax, 4
    mov     edx, OFFSET handles
    mov     eax, [edx+eax+H_OFF]
    call    s_hex
    mov     esi, OFFSET msg_dm3b
    mov     ecx, msg_dm3b_len
    call    s_conputs
    call    view_map
    call    dwait
    mov     esi, OFFSET msg_dm4
    mov     ecx, msg_dm4_len
    call    s_conputs
    call    mm_defrag           ; EAX = moved
    mov     ebx, eax
    call    s_condec
    mov     esi, OFFSET msg_dm4b
    mov     ecx, msg_dm4b_len
    call    s_conputs
    call    bfrag
    call    s_condec
    mov     esi, OFFSET msg_pct2
    mov     ecx, msg_pct2_len
    call    s_conputs
    call    view_map
    call    dwait
    mov     esi, OFFSET msg_dm5
    mov     ecx, msg_dm5_len
    call    s_conputs
    mov     ebx, 0
    call    h_valid             ; EDX=off, ECX=size
    mov     edi, pool_base
    add     edi, edx
    add     edi, 8
    mov     al, 55h
    cld
    rep     stosb               ; fill payload with 55h
    mov     ebx, 0
    mov     ecx, 16
    call    dump_bytes
    mov     esi, OFFSET msg_dm6
    mov     ecx, msg_dm6_len
    call    s_conputs
    mov     ebx, 2
    call    h_valid
    jnc     dm_c1
    jmp     dm_c2
dm_c1:
    mov     eax, pool_base
    add     eax, edx
    add     eax, 8
    add     eax, ecx
    mov     dword ptr [eax], 5A5A5A5Ah
dm_c2:
    call    mm_check
    mov     ebx, eax            ; stash (s_conputs clobbers EAX)
    mov     esi, OFFSET msg_chk0
    mov     ecx, msg_chk0_len
    call    s_conputs
    mov     eax, ebx
    call    s_condec
    call    s_connl
    mov     ebx, 2
    call    mm_ffree
    call    view_map
    call    dwait
    mov     esi, OFFSET msg_dm7
    mov     ecx, msg_dm7_len
    call    s_conputs
    call    h_leaks
    call    h_stats
    mov     esi, OFFSET msg_dm8
    mov     ecx, msg_dm8_len
    call    s_conputs
    call    view_map
    ret
h_demo ENDP

        END
