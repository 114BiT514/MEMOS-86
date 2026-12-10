; =====================================================================
; src/ui_view.asm - HUD, memory map, legend (L4)              [TASK M4-3]
; ---------------------------------------------------------------------
; view_map renders rows 0-19 of the screen:
;   r0-1  HUD (colored text via s_gotoxy/s_color/s_print)
;   r2-17 64x16 cell map, one WriteConsoleOutputA per render. Each cell
;         covers 64 granules (1KB); priority: corrupt > locked > alloc
;   r18   colored legend, r19 separator line
; When stdout is redirected (batch mode) the same data goes out as text
; HUD lines plus a 16x64 ASCII map, so transcripts stay useful.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

EXTERN  hstdout:DWORD, g_isconsole:DWORD
EXTERN  s_print:PROC, s_dec:PROC, s_crlf:PROC, s_gotoxy:PROC, s_color:PROC
EXTERN  s_consync:PROC
EXTERN  bit_test:PROC, mm_freeram:PROC, mm_largest:PROC, mm_leaks:PROC
EXTERN  pool_base:DWORD, handles:BYTE, bm_alloc:BYTE, chk_map:BYTE
EXTERN  strategy:DWORD
EXTERN  s_use:DWORD, s_alloc:DWORD, s_free:DWORD, s_fail:DWORD
EXTERN  s_corrupt:DWORD, s_moved:DWORD, s_peak:DWORD

PUBLIC  view_map

.DATA
charinfo        DD 1024 DUP(?)      ; CHAR_INFO block: ' ' | attr<<16
txtmap          DB 1024 DUP(?)      ; ASCII map for redirected output
vm_rect         DD ?                ; WriteConsoleOutputA buffer-size COORD
vm_brect        DD ?                ; WriteConsoleOutputA screen SMALL_RECT
vm_free         DD ?
vm_large        DD ?
vm_frag         DD ?
vm_hnd          DD ?
sep80           DB 80 DUP('-')
pad16           DB 16 DUP(' ')
lg1             DB ' cyan = allocated '
lg1_len         EQU $ - lg1
lg2             DB ' yellow = locked '
lg2_len         EQU $ - lg2
lg3             DB ' gray = free '
lg3_len         EQU $ - lg3
lg4             DB ' red = corrupt '
lg4_len         EQU $ - lg4
pad17           DB 17 DUP(' ')
msg_bd          DB 'BD'
msg_ff          DB 'FF'
msg_h_strategy  DB 'strategy='
msg_h_strategy_l EQU $ - msg_h_strategy
msg_h_pool      DB ' pool=1MB use='
msg_h_pool_len  EQU $ - msg_h_pool
msg_h_free      DB ' free='
msg_h_free_len  EQU $ - msg_h_free
msg_h_largest   DB ' largest='
msg_h_largest_len EQU $ - msg_h_largest
msg_h_frag      DB ' frag='
msg_h_frag_len  EQU $ - msg_h_frag
msg_h_handles   DB 'handles='
msg_h_handles_l EQU $ - msg_h_handles
msg_h_slash     DB '/256 alloc='
msg_h_slash_len EQU $ - msg_h_slash
msg_h_freen     DB ' free='
msg_h_freen_len EQU $ - msg_h_freen
msg_h_fail      DB ' fail='
msg_h_fail_len  EQU $ - msg_h_fail
msg_h_moved     DB ' moved='
msg_h_moved_len EQU $ - msg_h_moved
msg_h_corrupt   DB ' corrupt='
msg_h_corrupt_len EQU $ - msg_h_corrupt
msg_h_peak      DB ' peak='
msg_h_peak_len  EQU $ - msg_h_peak
msg_pct_v       DB '%'
msg_tlegend     DB '#=alloc L=locked X=corrupt .=free',0Dh,0Ah
msg_tlegend_len EQU $ - msg_tlegend

.CODE
; ---------------------------------------------------------------------
; view_map - render HUD + map + legend (graphical or text variant)
; ---------------------------------------------------------------------
view_map PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    call    vm_scan             ; txtmap[0..1023] filled with cell chars
    ; ---- HUD row 0 ----
    cmp     g_isconsole, 0
    je      ht0_plain
    mov     ax, 0
    mov     dx, ROW_HUD
    call    s_gotoxy
    mov     eax, 0Ah
    call    s_color
ht0_plain:
    mov     esi, OFFSET msg_h_strategy
    mov     ecx, msg_h_strategy_l
    call    s_print
    mov     eax, strategy
    cmp     eax, STRAT_FF
    je      ht0_ff
    mov     esi, OFFSET msg_bd
    jmp     ht0_s
ht0_ff:
    mov     esi, OFFSET msg_ff
ht0_s:
    mov     ecx, 2
    call    s_print
    mov     esi, OFFSET msg_h_pool
    mov     ecx, msg_h_pool_len
    call    s_print
    mov     eax, s_use
    call    s_dec
    mov     esi, OFFSET msg_h_free
    mov     ecx, msg_h_free_len
    call    s_print
    call    mm_freeram
    mov     vm_free, eax
    call    s_dec
    mov     esi, OFFSET msg_h_largest
    mov     ecx, msg_h_largest_len
    call    s_print
    call    mm_largest
    mov     vm_large, eax
    call    s_dec
    mov     esi, OFFSET msg_h_frag
    mov     ecx, msg_h_frag_len
    call    s_print
    mov     eax, vm_free
    sub     eax, vm_large
    imul    eax, eax, 100
    cmp     dword ptr vm_free, 0
    je      ht0_z
    xor     edx, edx
    div     dword ptr vm_free
    jmp     ht0_p
ht0_z:
    xor     eax, eax
ht0_p:
    call    s_dec
    mov     esi, OFFSET msg_pct_v
    mov     ecx, 1
    call    s_print
    cmp     g_isconsole, 0
    je      ht0_crlf
    mov     esi, OFFSET pad16
    mov     ecx, 16
    call    s_print
    jmp     ht0_r1
ht0_crlf:
    call    s_crlf
ht0_r1:
    ; ---- HUD row 1 ----
    cmp     g_isconsole, 0
    je      ht1_plain
    mov     ax, 0
    mov     dx, ROW_HUD+1
    call    s_gotoxy
    mov     eax, 0Bh
    call    s_color
ht1_plain:
    call    mm_leaks            ; EAX = live handle count
    mov     vm_hnd, eax
    mov     esi, OFFSET msg_h_handles
    mov     ecx, msg_h_handles_l
    call    s_print
    mov     eax, vm_hnd
    call    s_dec
    mov     esi, OFFSET msg_h_slash
    mov     ecx, msg_h_slash_len
    call    s_print
    mov     eax, s_alloc
    call    s_dec
    mov     esi, OFFSET msg_h_freen
    mov     ecx, msg_h_freen_len
    call    s_print
    mov     eax, s_free
    call    s_dec
    mov     esi, OFFSET msg_h_fail
    mov     ecx, msg_h_fail_len
    call    s_print
    mov     eax, s_fail
    call    s_dec
    mov     esi, OFFSET msg_h_moved
    mov     ecx, msg_h_moved_len
    call    s_print
    mov     eax, s_moved
    call    s_dec
    mov     esi, OFFSET msg_h_corrupt
    mov     ecx, msg_h_corrupt_len
    call    s_print
    mov     eax, s_corrupt
    call    s_dec
    mov     esi, OFFSET msg_h_peak
    mov     ecx, msg_h_peak_len
    call    s_print
    mov     eax, s_peak
    call    s_dec
    cmp     g_isconsole, 0
    je      ht1_crlf
    mov     esi, OFFSET pad16
    mov     ecx, 16
    call    s_print
    jmp     ht1_map
ht1_crlf:
    call    s_crlf
ht1_map:
    ; ---- the map ----
    cmp     g_isconsole, 0
    je      vm_textmap
    call    vm_convert
    mov     eax, MAP_COLS OR (MAP_ROWS SHL 16)      ; COORD buffer size
    mov     vm_rect, eax
    mov     eax, ROW_MAP SHL 8 OR 63 SHL 16 OR (ROW_MAP+MAP_ROWS-1) SHL 24
    mov     vm_brect, eax       ; SMALL_RECT target on screen
    invoke  WriteConsoleOutputA, hstdout, OFFSET charinfo, vm_rect, 0, OFFSET vm_brect
    call    vm_legend
    call    vm_sep
    jmp     vm_fin
vm_textmap:
    mov     esi, OFFSET msg_tlegend
    mov     ecx, msg_tlegend_len
    call    s_print
    xor     ebx, ebx            ; row
vmt_r:
    mov     eax, ebx
    shl     eax, 6              ; row * 64
    lea     esi, txtmap[eax]
    mov     ecx, 64
    call    s_print
    call    s_crlf
    inc     ebx
    cmp     ebx, MAP_ROWS
    jb      vmt_r
vm_fin:
    cmp     g_isconsole, 0
    je      vm_fin2
    mov     eax, 07h
    call    s_color
    call    s_consync
vm_fin2:
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret
view_map ENDP

; ---------------------------------------------------------------------
; vm_scan - classify all 1024 cells into txtmap chars
;   '.' free  '#' allocated  'L' locked block  'X' corrupt granule
; per-cell priority: corrupt > locked > allocated > free
; clobbers: EAX, ECX, EDX, ESI, EDI, EBP
; ---------------------------------------------------------------------
vm_scan PROC
    xor     esi, esi            ; cell index
vms_cell:
    mov     bl, '.'             ; default cell char
    mov     ebp, esi
    shl     ebp, 6              ; first granule = cell * 64
    mov     edi, 64             ; granules per cell
vms_g:
    mov     eax, OFFSET chk_map
    mov     edx, ebp
    call    bit_test
    test    al, al
    jz      vms_g1
    mov     bl, 'X'
    jmp     vms_store           ; corrupt: highest priority, stop scanning
vms_g1:
    mov     eax, OFFSET bm_alloc
    mov     edx, ebp
    call    bit_test
    test    al, al
    jz      vms_g2
    mov     bl, '#'
    ; allocated: locked? via the block's handle backref
    mov     eax, pool_base
    mov     ecx, ebp
    shl     ecx, 4
    mov     eax, [eax+ecx+4]    ; handle at block+4
    cmp     eax, MAX_HANDLES
    jae     vms_g2
    mov     ecx, eax
    shl     ecx, 4
    mov     edx, OFFSET handles
    cmp     byte ptr [edx+ecx+H_STATUS], 1
    jne     vms_g2
    cmp     byte ptr [edx+ecx+H_LOCK], 0
    je      vms_g2
    mov     bl, 'L'
vms_g2:
    inc     ebp
    dec     edi
    jnz     vms_g
vms_store:
    mov     txtmap[esi], bl
    inc     esi
    cmp     esi, 1024
    jb      vms_cell
    ret
vm_scan ENDP

; ---------------------------------------------------------------------
; vm_convert - txtmap chars -> CHAR_INFO block (attr per char)
; clobbers: EAX, EBX, ESI
; ---------------------------------------------------------------------
vm_convert PROC
    xor     esi, esi
vmc_loop:
    mov     ebx, ATTR_FREE
    mov     al, txtmap[esi]
    cmp     al, '#'
    je      vmc_a
    cmp     al, 'L'
    je      vmc_l
    cmp     al, 'X'
    je      vmc_x
    jmp     vmc_st
vmc_a:
    mov     ebx, ATTR_ALLOC
    jmp     vmc_st
vmc_l:
    mov     ebx, ATTR_LOCK
    jmp     vmc_st
vmc_x:
    mov     ebx, ATTR_CORRUPT
vmc_st:
    mov     eax, ebx
    shl     eax, 16
    or      eax, 0020h          ; CHAR_INFO: ' ' | attr<<16
    mov     charinfo[esi*4], eax
    inc     esi
    cmp     esi, 1024
    jb      vmc_loop
    ret
vm_convert ENDP

; ---------------------------------------------------------------------
; vm_legend / vm_sep - rows 18 and 19 (console mode only)
; ---------------------------------------------------------------------
vm_legend PROC
    mov     ax, 0
    mov     dx, ROW_LEG
    call    s_gotoxy
    mov     eax, ATTR_ALLOC
    call    s_color
    mov     esi, OFFSET lg1
    mov     ecx, lg1_len
    call    s_print
    mov     eax, ATTR_LOCK
    call    s_color
    mov     esi, OFFSET lg2
    mov     ecx, lg2_len
    call    s_print
    mov     eax, ATTR_FREE
    call    s_color
    mov     esi, OFFSET lg3
    mov     ecx, lg3_len
    call    s_print
    mov     eax, ATTR_CORRUPT
    call    s_color
    mov     esi, OFFSET lg4
    mov     ecx, lg4_len
    call    s_print
    mov     eax, ATTR_FREE
    call    s_color
    mov     esi, OFFSET pad17
    mov     ecx, 17
    call    s_print
    ret
vm_legend ENDP

vm_sep PROC
    mov     ax, 0
    mov     dx, ROW_LEG+1
    call    s_gotoxy
    mov     eax, 08h
    call    s_color
    mov     esi, OFFSET sep80
    mov     ecx, 80
    call    s_print
    ret
vm_sep ENDP

        END
