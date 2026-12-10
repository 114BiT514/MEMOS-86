; =====================================================================
; src/sys_util.asm - platform layer L0                        [TASK M4-1]
; ---------------------------------------------------------------------
; Console plumbing, line input, timing and the pool allocator.
; Text output always goes through s_print (WriteFile) so it works both
; on a real console and redirected; the console API is used only for
; color, cursor positioning, the map block and the scroll region.
; The console area (rows ROW_CON..ROW_CON+CON_ROWS-1) keeps its own
; cursor tracking (con_row/con_col); the s_con* primitives maintain it
; and scroll the region - never the whole screen.
; Function set of ARCHITECTURE.md section 5.1 plus s_dec/s_hex/s_hex2/
; s_atou and the s_con* helpers used by the shell.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  s_console_init, s_print, s_dec, s_hex, s_hex2, s_crlf, s_color
PUBLIC  s_gotoxy, s_cls, s_getline, s_ticks, s_wait, s_rand, s_poolalloc
PUBLIC  s_memmove, s_atou
PUBLIC  s_conhome, s_consync, s_conputs, s_condec, s_connl, s_conscroll
PUBLIC  s_conprompt, s_confresh
PUBLIC  hstdout, hstdin, written, g_isconsole, con_row, con_col, seed

.DATA
hstdout         DD ?
hstdin          DD ?
written         DD ?
g_isconsole     DD 0                ; 1 = both std handles are a console
con_row         DD 0                ; console-area row 0..CON_ROWS-1
con_col         DD 0                ; console-area column 0..79
seed            DD 1234h            ; fixed LCG seed (deterministic)
decbuf          DB 12 DUP(?)
hexbuf          DB '0','x',8 DUP('0')
hx2buf          DB 2 DUP('0')
csbi            DB 24 DUP(?)        ; CONSOLE_SCREEN_BUFFER_INFO
curinfo         DD 2 DUP(?)         ; CONSOLE_CURSOR_INFO
modebuf         DD ?
scrl_fill       DD 00070020h        ; CHAR_INFO: ' ' on attribute 07h
scrl_rect       DD ?
scrl_dest       DD ?
msg_title       DB 'MEMOS-86',0
msg_prompt      DB 'MEMOS> '
msg_crlf        DB 0Dh,0Ah

.CODE
; ---------------------------------------------------------------------
; s_console_init - grab std handles, detect console, hide cursor
; out: EAX = stdout handle (per section 5.1)
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
s_console_init PROC
    invoke  GetStdHandle, STD_OUTPUT_HANDLE
    mov     hstdout, eax
    invoke  GetStdHandle, STD_INPUT_HANDLE
    mov     hstdin, eax
    ; console detection: both handles must accept GetConsoleMode
    invoke  GetConsoleMode, hstdin, OFFSET modebuf
    test    eax, eax
    jz      sci_noc
    invoke  GetConsoleMode, hstdout, OFFSET modebuf
    test    eax, eax
    jz      sci_noc
    mov     g_isconsole, 1
    jmp     sci_title
sci_noc:
    mov     g_isconsole, 0
sci_title:
    invoke  SetConsoleTitleA, OFFSET msg_title
    cmp     g_isconsole, 0
    je      sci_ret
    invoke  GetConsoleCursorInfo, hstdout, OFFSET curinfo
    test    eax, eax
    jz      sci_ret
    mov     curinfo[4], 0       ; bVisible = 0 (cursor stays hidden)
    invoke  SetConsoleCursorInfo, hstdout, OFFSET curinfo
sci_ret:
    mov     eax, hstdout
    ret
s_console_init ENDP

; ---------------------------------------------------------------------
; s_print - raw text out via WriteFile (console and redirected)
; in:  ESI = buffer, ECX = length
; clobbers: EAX, ECX, EDX ; preserves ESI
; ---------------------------------------------------------------------
s_print PROC
    push    esi
    push    ecx
    invoke  WriteFile, hstdout, esi, ecx, OFFSET written, NULL
    pop     ecx
    pop     esi
    ret
s_print ENDP

; ---------------------------------------------------------------------
; s_dec - print EAX as unsigned decimal
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_dec PROC
    push    ebx
    push    esi
    push    edi
    mov     ecx, 10
    mov     edi, OFFSET decbuf + 11
sd_loop:
    xor     edx, edx
    div     ecx
    add     dl, '0'
    mov     [edi], dl
    dec     edi
    test    eax, eax
    jnz     sd_loop
    inc     edi
    mov     ecx, OFFSET decbuf + 12
    sub     ecx, edi            ; length
    mov     esi, edi
    call    s_print
    pop     edi
    pop     esi
    pop     ebx
    ret
s_dec ENDP

; ---------------------------------------------------------------------
; s_hex - print EAX as 0x + 8 hex digits
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_hex PROC
    push    esi
    push    edi
    mov     edx, eax
    mov     edi, OFFSET hexbuf + 9
    mov     ecx, 8
sh_loop:
    mov     eax, edx
    and     al, 0Fh
    add     al, '0'
    cmp     al, '9'
    jbe     sh_store
    add     al, 7
sh_store:
    mov     [edi], al
    dec     edi
    shr     edx, 4
    loop    sh_loop
    mov     esi, OFFSET hexbuf
    mov     ecx, 10
    call    s_print
    pop     edi
    pop     esi
    ret
s_hex ENDP

; ---------------------------------------------------------------------
; s_hex2 - print AL as two hex digits
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_hex2 PROC
    push    eax
    push    ecx
    mov     edi, OFFSET hx2buf
    mov     cl, al
    shr     cl, 4
    call    hx_nib
    mov     cl, byte ptr [esp+4]    ; original AL
    and     cl, 0Fh
    call    hx_nib
    mov     esi, OFFSET hx2buf
    mov     ecx, 2
    call    s_print
    pop     ecx
    pop     eax
    ret
hx_nib:                             ; CL = nibble -> [edi] = ascii, edi++
    mov     al, cl
    add     al, '0'
    cmp     al, '9'
    jbe     hxn1
    add     al, 7
hxn1:
    mov     [edi], al
    inc     edi
    ret
s_hex2 ENDP

; ---------------------------------------------------------------------
; s_crlf - print CR LF
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_crlf PROC
    push    esi
    mov     esi, OFFSET msg_crlf
    mov     ecx, 2
    call    s_print
    pop     esi
    ret
s_crlf ENDP

; ---------------------------------------------------------------------
; s_color - set the console text attribute
; in:  AX = attribute ; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
s_color PROC
    invoke  SetConsoleTextAttribute, hstdout, eax
    ret
s_color ENDP

; ---------------------------------------------------------------------
; s_gotoxy - position the cursor
; in:  AX = column, DX = row ; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
s_gotoxy PROC
    and     eax, 0FFFFh
    push    edx
    shl     edx, 16
    or      eax, edx            ; COORD = col | row<<16
    pop     edx
    invoke  SetConsoleCursorPosition, hstdout, eax
    ret
s_gotoxy ENDP

; ---------------------------------------------------------------------
; s_cls - clear the whole screen buffer, cursor home
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
s_cls PROC
    invoke  GetConsoleScreenBufferInfo, hstdout, OFFSET csbi
    test    eax, eax
    jz      scl_ret             ; redirected output: nothing to clear
    movzx   eax, word ptr csbi[0]   ; dwSize.X
    movzx   ecx, word ptr csbi[2]   ; dwSize.Y
    mul     ecx                 ; cells = X * Y (fits 32 bits)
    mov     ecx, eax
    invoke  FillConsoleOutputCharacterA, hstdout, ' ', ecx, 0, OFFSET written
    invoke  FillConsoleOutputAttribute, hstdout, 07h, ecx, 0, OFFSET written
    xor     eax, eax
    xor     edx, edx
    call    s_gotoxy
scl_ret:
    ret
s_cls ENDP

; ---------------------------------------------------------------------
; s_getline - read one line from stdin (console line mode echoes)
; in:  EDI = buffer, ECX = max bytes
; out: EAX = length (trailing CR/LF stripped)
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
s_getline PROC
    push    ebx
    push    esi
    push    edi
    invoke  ReadFile, hstdin, edi, ecx, OFFSET written, 0
    test    eax, eax
    jz      gl_eof
    mov     eax, written        ; bytes read (0 at EOF)
gl_strip:
    test    eax, eax
    jz      gl_done
    mov     dl, [edi+eax-1]
    cmp     dl, 0Ah
    je      gl_cut
    cmp     dl, 0Dh
    je      gl_cut
    jmp     gl_done
gl_cut:
    dec     eax
    jmp     gl_strip
gl_eof:
    xor     eax, eax
gl_done:
    pop     edi
    pop     esi
    pop     ebx
    ret
s_getline ENDP

; ---------------------------------------------------------------------
; s_ticks - EAX = milliseconds since boot (GetTickCount)
; ---------------------------------------------------------------------
s_ticks PROC
    invoke  GetTickCount
    ret
s_ticks ENDP

; ---------------------------------------------------------------------
; s_wait - ECX = milliseconds
; ---------------------------------------------------------------------
s_wait PROC
    invoke  Sleep, ecx
    ret
s_wait ENDP

; ---------------------------------------------------------------------
; s_rand - 32-bit LCG: seed = seed*1103515245 + 12345
; out: EAX = random value ; clobbers: EAX
; ---------------------------------------------------------------------
s_rand PROC
    imul    eax, seed, 1103515245
    add     eax, 12345
    mov     seed, eax
    ret
s_rand ENDP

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
; s_memmove - forward copy inside the pool (defrag moves blocks DOWN,
; so a forward movsb never overwrites unread source bytes)
; in:  ESI = source, EDI = target, ECX = bytes (all may be clobbered)
; ---------------------------------------------------------------------
s_memmove PROC
    cld
    rep     movsb
    ret
s_memmove ENDP

; ---------------------------------------------------------------------
; s_atou - parse an unsigned decimal
; in:  ESI = digits, ECX = length
; out: EAX = value ; CF=1 on empty input or non-digit
; clobbers: EAX, ECX, EDX, ESI ; preserves EBX
; ---------------------------------------------------------------------
s_atou PROC
    push    esi
    push    ebx
    xor     eax, eax
    test    ecx, ecx
    jz      au_bad
    mov     ebx, 10
au_loop:
    mov     dl, [esi]
    sub     dl, '0'
    cmp     dl, 9
    ja      au_bad
    imul    eax, eax, 10
    movzx   edx, dl
    add     eax, edx
    inc     esi
    dec     ecx
    jnz     au_loop
    pop     ebx
    pop     esi
    clc
    ret
au_bad:
    pop     ebx
    pop     esi
    stc
    ret
s_atou ENDP

; ---------------------------------------------------------------------
; console-area primitives (rows ROW_CON..ROW_CON+CON_ROWS-1)
; ---------------------------------------------------------------------

; s_conhome - reset the console-area cursor to (0,0)
s_conhome PROC
    mov     con_row, 0
    mov     con_col, 0
    call    s_consync
    ret
s_conhome ENDP

; s_consync - place the hardware cursor at the tracked console-area pos
s_consync PROC
    mov     ax, word ptr con_col
    mov     dx, word ptr con_row
    add     dx, ROW_CON
    call    s_gotoxy
    ret
s_consync ENDP

; s_conscroll - scroll only the console-area rows up by one
s_conscroll PROC
    mov     eax, ROW_CON SHL 8 OR 79 SHL 16 OR (ROW_CON+CON_ROWS-1) SHL 24
    mov     scrl_rect, eax      ; SMALL_RECT: L=0 T=ROW_CON R=79 B=last
    mov     eax, (ROW_CON-1) SHL 16
    mov     scrl_dest, eax      ; dest COORD (0, ROW_CON-1)
    invoke  ScrollConsoleScreenBufferA, hstdout, OFFSET scrl_rect, 0, scrl_dest, OFFSET scrl_fill
    ret
s_conscroll ENDP

; s_connl - advance to the next console-area line (scrolls at the bottom);
; with redirected output this simply writes CRLF
s_connl PROC
    cmp     g_isconsole, 0
    je      cn_plain
    inc     con_row
    mov     con_col, 0
    cmp     con_row, CON_ROWS
    jb      cn_sync
    dec     con_row
    call    s_conscroll
    jmp     cn_sync
cn_plain:
    call    s_crlf
cn_sync:
    call    s_consync
    ret
s_connl ENDP

; s_confresh - start a fresh line if the current one is not empty
s_confresh PROC
    cmp     g_isconsole, 0
    je      cf_ret
    cmp     dword ptr con_col, 0
    je      cf_ret
    call    s_connl
cf_ret:
    ret
s_confresh ENDP

; ---------------------------------------------------------------------
; s_conputs - print text into the console area (handles LF, wraps at 80)
; in:  ESI = buffer, ECX = length
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_conputs PROC
    push    esi
    push    ebx
    mov     ebx, ecx            ; remaining
    test    ebx, ebx
    jz      cp_done
    cmp     g_isconsole, 0
    jne     cp_con
    call    s_print             ; redirected: one raw write
    jmp     cp_done
cp_con:
    mov     al, [esi]
    cmp     al, 0Ah
    je      cp_nl
    cmp     dword ptr con_col, 79
    jb      cp_w
    call    s_connl
cp_w:
    mov     ax, word ptr con_col
    mov     dx, word ptr con_row
    add     dx, ROW_CON
    call    s_gotoxy
    mov     eax, 07h
    call    s_color
    mov     ecx, 1
    call    s_print
    inc     con_col
    jmp     cp_adv
cp_nl:
    call    s_connl
cp_adv:
    inc     esi
    dec     ebx
    jnz     cp_con
cp_done:
    pop     ebx
    pop     esi
    ret
s_conputs ENDP

; ---------------------------------------------------------------------
; s_condec - print EAX as decimal into the console area
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_condec PROC
    push    ebx
    push    esi
    push    edi
    mov     ecx, 10
    mov     edi, OFFSET decbuf + 11
cd_loop:
    xor     edx, edx
    div     ecx
    add     dl, '0'
    mov     [edi], dl
    dec     edi
    test    eax, eax
    jnz     cd_loop
    inc     edi
    mov     ecx, OFFSET decbuf + 12
    sub     ecx, edi
    mov     esi, edi
    call    s_conputs
    pop     edi
    pop     esi
    pop     ebx
    ret
s_condec ENDP

; ---------------------------------------------------------------------
; s_conprompt - print "MEMOS> " (bright) at the tracked position
; clobbers: EAX, ECX, EDX, ESI
; ---------------------------------------------------------------------
s_conprompt PROC
    cmp     g_isconsole, 0
    je      cpr_plain
    mov     ax, word ptr con_col
    mov     dx, word ptr con_row
    add     dx, ROW_CON
    call    s_gotoxy
    mov     eax, 0Ah
    call    s_color
cpr_plain:
    mov     esi, OFFSET msg_prompt
    mov     ecx, 7
    call    s_print
    add     con_col, 7
    cmp     g_isconsole, 0
    je      cpr_ret
    call    s_consync
cpr_ret:
    ret
s_conprompt ENDP

        END
