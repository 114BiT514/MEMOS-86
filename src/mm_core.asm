; =====================================================================
; MEMOS-86 - src/mm_core.asm - total-control API + buddy core [TASK M1-1/2]
; ---------------------------------------------------------------------
; Exports: mm_init, mm_alloc, mm_free, mm_ffree, mm_resize, mm_defrag,
;          mm_setstrat, mm_largest, mm_freeram, pool_base,
;          free_head, bit_test, bit_set, bit_clr, strategy, ts_lo, ts_hi
; Tail span (TS, M5): mm_defrag leaves the free pool tail as ONE free
; span [ts_lo, ts_hi) instead of carving it into buddy blocks - that is
; what makes largest == freeram (frag 0%) after defrag. The span is born
; only in mm_defrag; everywhere else it is inert (ts_lo == ts_hi ==
; POOL_BYTES), so pre-defrag behavior is bit-identical to M1-M4.
; Internals: push_front, unlink, bd_alloc_body, bd_free_body
; CLOBBER NOTE: unlink / push_front destroy ESI and EDI (they use them as
; node pointers) - every caller reloads what it needs afterwards.
; Strategy dispatch: mm_alloc/free/ffree/resize route to bd_* or ff_*
; bodies via the strategy variable (mm_setstrat switches, empty heap only).
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  mm_init, mm_alloc, mm_free, mm_ffree, mm_resize, mm_defrag
PUBLIC  mm_setstrat, mm_largest, mm_freeram, pool_base
PUBLIC  free_head, bit_test, bit_set, bit_clr, strategy, ts_lo, ts_hi
EXTERN  handles:BYTE, bm_alloc:BYTE, bm_free:BYTE
EXTERN  s_alloc:DWORD, s_free:DWORD, s_fail:DWORD, s_corrupt:DWORD
EXTERN  s_use:DWORD, s_peak:DWORD, s_req:DWORD, s_moved:DWORD
EXTERN  ff_head:DWORD
EXTERN  h_init:PROC, h_take:PROC, h_release:PROC, h_valid:PROC
EXTERN  g_verify:PROC, s_memmove:PROC, mm_leaks:PROC
EXTERN  s_poolalloc:PROC
EXTERN  ff_alloc_body:PROC, ff_free_body:PROC, ff_rebuild:PROC

.DATA
pool_base       DD ?                    ; VirtualAlloc base of the 1MB pool
strategy        DD ?                    ; STRAT_BD / STRAT_FF
free_head       DD 17 DUP(?)            ; per-order free list heads (offsets)
rs_off          DD ?                    ; mm_resize scratch: old block off
rs_size         DD ?                    ;   old requested size
rs_order        DD ?                    ;   old block order (BD)
rs_blk          DD ?                    ;   old block bytes
df_a            DD ?                    ; mm_defrag scratch: gap start (bytes)
df_e            DD ?                    ;   gap end (bytes)
df_o            DD ?                    ;   carving order
df_moved        DD ?                    ;   moved block count
df_lb           DD ?                    ;   largest free before
df_n            DD ?                    ;   live blocks left to process
df_pe           DD ?                    ;   previous block end (bytes)
df_off2         DD ?                    ;   current gap end (bytes)
df_blk2         DD ?                    ;   current block bytes
df_used         DB 256 DUP(0)           ;   per-handle processed flags
dff_prev        DD ?                    ;   FF rebuild: previous node offset
ts_lo           DD ?                    ; tail span start (== ts_hi when empty)
ts_hi           DD ?                    ; tail span end (POOL_BYTES when born)

.CODE
; ---------------------------------------------------------------------
; in: AL = character ; preserves all registers
; ---------------------------------------------------------------------

; ---------------------------------------------------------------------
; preserves all registers except EAX
; ---------------------------------------------------------------------
; bit_test - test one granule bit in a bitmap
; in:  EAX = bitmap base VA, EDX = granule index
; out: AL = bit value (nonzero = set)
; clobbers: EAX, ECX, EDX (EBX/ESI/EDI/EBP preserved)
; ---------------------------------------------------------------------
bit_test PROC
    push    ebx
    mov     ebx, edx
    shr     ebx, 3              ; byte index
    add     ebx, eax            ; byte address
    mov     eax, edx
    and     eax, 7              ; bit position
    mov     cl, al
    mov     dl, 80h
    shr     dl, cl              ; DL = mask
    mov     al, [ebx]           ; byte
    and     al, dl              ; AL = bit value
    pop     ebx
    ret
bit_test ENDP

; ---------------------------------------------------------------------
; bit_set - set one granule bit
; in:  EAX = bitmap base VA, EDX = granule index
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
bit_set PROC
    push    ebx
    mov     ebx, edx
    shr     ebx, 3
    add     ebx, eax            ; byte address
    mov     eax, edx
    and     eax, 7
    mov     cl, al
    mov     dl, 80h
    shr     dl, cl              ; DL = mask
    or      byte ptr [ebx], dl
    pop     ebx
    ret
bit_set ENDP

; ---------------------------------------------------------------------
; bit_clr - clear one granule bit
; in:  EAX = bitmap base VA, EDX = granule index
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
bit_clr PROC
    push    ebx
    mov     ebx, edx
    shr     ebx, 3
    add     ebx, eax
    mov     eax, edx
    and     eax, 7
    mov     cl, al
    mov     dl, 80h
    shr     dl, cl
    not     dl
    and     byte ptr [ebx], dl
    pop     ebx
    ret
bit_clr ENDP

; ---------------------------------------------------------------------
; push_front - insert a free block at the head of its order list
; in:  EDX = block offset, AL = order
; CLOBBERS: EAX, ECX, EDX, ESI, EDI
; ---------------------------------------------------------------------
push_front PROC
    movzx   ecx, al             ; order index
    mov     esi, pool_base
    lea     esi, [esi+edx]      ; node VA
    mov     eax, [free_head+ecx*4]  ; current head (offset or NIL)
    mov     [esi], eax          ; node.FLINK = head
    mov     dword ptr [esi+4], NIL  ; node.BLINK = NIL
    cmp     eax, NIL
    je      pf_sethead
    mov     edi, pool_base
    lea     edi, [edi+eax]      ; old head VA
    mov     [edi+4], edx        ; old head.BLINK = b
pf_sethead:
    mov     [free_head+ecx*4], edx
    ret
push_front ENDP

; ---------------------------------------------------------------------
; unlink - remove a free block from its order list
; in:  EDX = block offset, AL = order
; CLOBBERS: EAX, ECX, EDX, ESI, EDI
; ---------------------------------------------------------------------
unlink PROC
    movzx   ecx, al             ; order index
    mov     esi, pool_base
    lea     esi, [esi+edx]      ; node VA
    mov     eax, [esi]          ; FLINK (next)
    mov     edi, [esi+4]        ; BLINK (prev)
    cmp     eax, NIL
    je      ul_prev
    push    esi
    mov     esi, pool_base
    lea     esi, [esi+eax]      ; next node VA
    mov     [esi+4], edi        ; next.BLINK = prev
    pop     esi
ul_prev:
    cmp     edi, NIL
    je      ul_head
    push    esi
    mov     esi, pool_base
    lea     esi, [esi+edi]      ; prev node VA
    mov     [esi], eax          ; prev.FLINK = next
    pop     esi
    jmp     ul_ret
ul_head:
    mov     [free_head+ecx*4], eax  ; node was head: head = next
ul_ret:
    ret
unlink ENDP

; ---------------------------------------------------------------------
; mm_init - allocate pool, zero all structures, seed order-16 block
; in:  none
; out: CF=0 ok / CF=1 + EAX=E_DOSMEM
; clobbers: all
; ---------------------------------------------------------------------
mm_init PROC
    call    s_poolalloc         ; EAX = pool base or NULL
    test    eax, eax
    jz      mi_fail
    mov     pool_base, eax
    mov     dword ptr strategy, STRAT_BD
    ; zero bm_alloc (8192 bytes):
    mov     edi, OFFSET bm_alloc
    mov     ecx, 8192/4
    xor     eax, eax
    cld
    rep     stosd
    ; zero bm_free (17 x 8192 bytes):
    mov     edi, OFFSET bm_free
    mov     ecx, 139264/4
    rep     stosd
    ; zero stats (8 dwords, s_alloc..s_req are consecutive):
    mov     edi, OFFSET s_alloc
    mov     ecx, 8
    rep     stosd
    ; free_head[] = NIL:
    mov     edi, OFFSET free_head
    mov     ecx, MAX_ORDER+1
    mov     eax, NIL
    rep     stosd
    ; zero handle table:
    call    h_init
    ; seed the free structures through the strategy switch (BD default):
    mov     al, STRAT_BD
    call    mm_setstrat
    clc
    ret
mi_fail:
    mov     eax, E_DOSMEM
    stc
    ret
mm_init ENDP

; ---------------------------------------------------------------------
; bd_alloc_body - buddy allocation body
; in:  EBX = handle, ECX = size (validated)
; out: CF=0: EDX = off, AL = order (handle entry filled by this body)
;      CF=1: EAX = E_NOMEM
; clobbers: EAX, ECX, EDX, ESI, EDI, EBP (EBX preserved)
; ---------------------------------------------------------------------
bd_alloc_body PROC
    push    ecx                 ; [esp] = size
    lea     edx, [ecx+12]       ; need = size + 12
    xor     esi, esi            ; o = 0
    mov     edi, 16             ; block bytes = 16 << o
bab_order:
    cmp     edi, edx
    jae     bab_scan
    inc     esi
    add     edi, edi
    cmp     esi, MAX_ORDER
    ja      bab_nomem
    jmp     bab_order
bab_scan:
    mov     ebp, esi            ; EBP = target order
bab_scan1:
    cmp     esi, MAX_ORDER
    ja      bab_nomem
    mov     eax, [free_head+esi*4]
    cmp     eax, NIL
    jne     bab_have
    inc     esi
    jmp     bab_scan1
bab_have:
    ; EAX = b (head of order o2), ESI = o2, EBP = o, EDI = block bytes
    push    eax                 ; [esp]=b
    push    esi                 ; [esp]=o2, [esp+4]=b
    push    edi                 ; [esp]=blk, [esp+4]=o2, [esp+8]=b, [esp+12]=size
    mov     edx, [esp+8]        ; b
    mov     eax, esi            ; AL = o2
    call    unlink              ; CLOBBERS ESI
    ; clear bm_free[o2] at g = b/16 (o2 reloaded from stack):
    mov     eax, OFFSET bm_free
    mov     ecx, [esp+4]
    shl     ecx, 13
    add     eax, ecx
    mov     edx, [esp+8]
    shr     edx, 4
    call    bit_clr
bab_split:
    mov     esi, [esp+4]        ; o2
    cmp     esi, ebp            ; o2 <= o -> done splitting
    jbe     bab_carve
    dec     esi
    mov     [esp+4], esi        ; o2--
    mov     eax, 16
    mov     ecx, esi            ; cl = o2
    shl     eax, cl             ; EAX = buddy delta (16 << o2)
    mov     edx, [esp+8]        ; b
    add     edx, eax            ; EDX = buddy offset
    mov     eax, esi            ; AL = o2
    call    push_front          ; CLOBBERS ESI
    mov     esi, [esp+4]        ; reload o2 (push_front destroyed it)
    ; set bm_free[o2] at g = b/16 + (1 << o2):
    mov     eax, OFFSET bm_free
    mov     ecx, esi
    shl     ecx, 13
    add     eax, ecx
    mov     edx, [esp+8]        ; b
    shr     edx, 4
    push    eax
    mov     eax, 1
    mov     ecx, esi
    shl     eax, cl             ; 2^o2
    add     edx, eax
    pop     eax
    call    bit_set
    jmp     bab_split
bab_carve:
    ; stack: [esp]=blk, [esp+4]=o2, [esp+8]=b, [esp+12]=size
    mov     edx, [esp+8]        ; EDX = off (return value)
    mov     esi, pool_base
    lea     esi, [esi+edx]      ; block VA
    mov     dword ptr [esi], MAGIC_ALLOC
    mov     [esi+4], ebx        ; handle backref
    mov     ecx, [esp+12]       ; size
    lea     eax, [esi+ecx+8]    ; tail VA
    mov     dword ptr [eax], MAGIC_TAIL
    lea     edi, [esi+8]        ; payload start
    xor     eax, eax
    cld
    rep     stosb               ; zero payload
    add     edi, 4              ; skip the tail canary
    mov     ecx, [esp]          ; blk bytes
    sub     ecx, [esp+12]       ; - size
    sub     ecx, 12             ; padding after tail
    rep     stosb               ; zero padding (0..15 bytes)
    ; set bm_alloc at g = b/16:
    mov     eax, OFFSET bm_alloc
    mov     edx, [esp+8]
    shr     edx, 4
    call    bit_set
    ; fill handle entry:
    mov     ecx, ebx
    shl     ecx, 4
    mov     edi, OFFSET handles
    add     edi, ecx
    mov     byte ptr [edi+H_STATUS], 1
    mov     byte ptr [edi+H_LOCK], 0
    mov     eax, ebp            ; AL = order
    mov     byte ptr [edi+H_ORDER], al
    mov     byte ptr [edi+H_FLAGS], 0
    mov     eax, [esp+12]
    mov     [edi+H_SIZE], eax
    mov     eax, [esp]
    mov     [edi+H_BLK], eax
    mov     edx, [esp+8]        ; reload off (bit_set destroyed EDX)
    mov     [edi+H_OFF], edx
    add     esp, 16             ; pop blk/o2/b/size
    mov     eax, ebp            ; AL = order
    clc
    ret
bab_nomem:
    ; no buddy block fits: try the tail span [ts_lo, ts_hi). Blocks are
    ; carved buddy-aligned - from the bottom when ts_lo is blk-aligned,
    ; otherwise from the (always aligned) span end.
    mov     ecx, ebp            ; target order
    mov     eax, 16
    shl     eax, cl             ; EAX = blk
    mov     edx, ts_lo
    mov     ecx, eax
    dec     ecx
    test    edx, ecx            ; ts_lo aligned to blk?
    jnz     bab_ttop
    mov     ecx, ts_hi
    sub     ecx, edx            ; span bytes
    cmp     ecx, eax            ; blk fits?
    jb      bab_ttop
    add     ts_lo, eax          ; consume from the bottom
    jmp     bab_tsdo
bab_ttop:
    mov     ecx, ts_hi
    sub     ecx, ts_lo
    cmp     ecx, eax
    jb      bab_retnm
    sub     ecx, eax
    mov     ts_hi, ecx          ; consume from the top
    mov     edx, ecx            ; b = ts_hi - blk
bab_tsdo:
    push    edx                 ; bab_carve stack layout: [esp]=blk,
    push    ebp                 ;   [esp+4]=o2, [esp+8]=b, [esp+12]=size
    push    eax                 ; blk
    jmp     bab_carve
bab_retnm:
    add     esp, 4              ; pop size
    mov     eax, E_NOMEM
    stc
    ret
bd_alloc_body ENDP

; ---------------------------------------------------------------------
; bd_free_body - buddy free body (clear bm_alloc, coalesce, insert)
; in:  EDX = block offset, ECX = size (unused by BD), AL = order
; clobbers: EAX, ECX, EDX, ESI, EDI, EBX
; ---------------------------------------------------------------------
bd_free_body PROC
    movzx   esi, al             ; ESI = order (working copy)
    push    esi                 ; [esp] = saved order
    ; clear bm_alloc at g = b/16:
    push    edx                 ; [esp]=b, [esp+4]=saved order
    mov     eax, OFFSET bm_alloc
    shr     edx, 4
    call    bit_clr
    pop     edx                 ; b
    ; diagnostic MAGIC_FREE at node+8:
    mov     eax, pool_base
    lea     eax, [eax+edx+8]
    mov     dword ptr [eax], MAGIC_FREE
    push    edx                 ; [esp]=b, [esp+4]=saved order
bdf_loop:
    cmp     esi, MAX_ORDER
    jae     bdf_ins             ; o == 16: no buddy
    mov     eax, 16
    mov     ecx, esi            ; cl = o
    shl     eax, cl             ; delta = 16 << o
    mov     ecx, [esp]          ; b
    xor     ecx, eax            ; buddy = b XOR delta
    push    ecx                 ; [esp]=buddy, [esp+4]=b, [esp+8]=saved order
    ; is buddy free at order o?
    mov     eax, OFFSET bm_free
    mov     edx, esi
    shl     edx, 13
    add     eax, edx
    mov     edx, [esp]          ; buddy
    shr     edx, 4
    call    bit_test
    test    al, al
    jz      bdf_done
    ; coalesce: unlink buddy, clear its bm_free bit
    mov     edx, [esp]          ; buddy
    mov     eax, esi            ; AL = o
    call    unlink              ; CLOBBERS ESI
    mov     esi, [esp+8]        ; reload order
    mov     eax, OFFSET bm_free
    mov     edx, esi
    shl     edx, 13
    add     eax, edx
    mov     edx, [esp]          ; buddy
    shr     edx, 4
    call    bit_clr
    ; b = b AND ~delta (lower half); o = o + 1
    mov     eax, 16
    mov     ecx, esi
    shl     eax, cl             ; delta
    not     eax
    and     [esp+4], eax
    inc     esi
    mov     [esp+8], esi        ; update saved order
    add     esp, 4              ; discard buddy
    jmp     bdf_loop
bdf_done:
    add     esp, 4              ; discard buddy
bdf_ins:
    mov     edx, [esp]          ; b (the coalesce loop clobbered EDX)
    ; tail-span absorption: a block ending at ts_lo extends the span
    ; downward, a block starting at ts_hi extends it upward (no list
    ; insert, no bm_free bit - the span is not a buddy structure).
    ; The rules only fire while a span EXISTS (ts_lo < ts_hi) - with the
    ; span empty (ts_lo == ts_hi == POOL_BYTES) every free takes the
    ; normal buddy path, so pre-defrag behavior is unchanged.
    mov     eax, 16
    mov     ecx, esi
    shl     eax, cl             ; blk
    mov     ecx, ts_lo
    cmp     ecx, ts_hi
    jae     bdf_reg             ; no span: plain buddy insert
    lea     edi, [edx+eax]      ; b + blk
    cmp     edi, ecx
    jne     bdf_ts2
    mov     ts_lo, edx          ; absorb into the span
    add     esp, 4              ; pop b
    pop     esi                 ; discard saved order
    ret
bdf_ts2:
    cmp     edx, ts_hi
    jne     bdf_reg
    add     ts_hi, eax          ; absorb into the span
    add     esp, 4              ; pop b
    pop     esi                 ; discard saved order
    ret
bdf_reg:
    mov     edx, [esp]          ; b
    mov     eax, esi            ; AL = o
    call    push_front          ; CLOBBERS ESI
    mov     esi, [esp+4]        ; reload order
    mov     eax, OFFSET bm_free
    mov     edx, esi
    shl     edx, 13
    add     eax, edx
    mov     edx, [esp]          ; b
    shr     edx, 4
    call    bit_set
    add     esp, 4              ; pop b
    pop     esi                 ; discard saved order
    ret
bd_free_body ENDP

; ---------------------------------------------------------------------
; mm_alloc - allocate (total control)
; in:  ECX = size (1..MAX_PAYLOAD)
; out: CF=0: EAX = handle / CF=1: EAX = E_NOMEM | E_BADSIZE | E_HNDFULL
; preserves: EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
mm_alloc PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    mov     ebp, ecx            ; EBP = size (h_take clobbers ECX!)
    test    ebp, ebp
    jz      ma_badsize
    cmp     ebp, MAX_PAYLOAD
    ja      ma_badsize
    call    h_take              ; EAX = handle or NIL (ECX destroyed)
    cmp     eax, NIL
    je      ma_hndfull
    mov     ebx, eax            ; EBX = handle
    mov     eax, ebp
    add     s_req, eax
    mov     ecx, ebp            ; ECX = size for the body
    cmp     dword ptr strategy, STRAT_FF
    je      ma_ff
    call    bd_alloc_body
    jmp     ma_bj
ma_ff:
    call    ff_alloc_body
ma_bj:
    jnc     ma_ok
    ; body failed: release the taken slot, propagate error
    push    eax
    call    h_release
    pop     eax
    inc     s_fail
    stc
    jmp     ma_ret
ma_ok:
    inc     s_alloc
    mov     ecx, ebx
    shl     ecx, 4
    mov     edx, OFFSET handles
    mov     eax, [edx+ecx+H_SIZE]
    add     s_use, eax
    cmp     eax, s_peak
    jbe     ma_nopk
    mov     s_peak, eax
ma_nopk:
    mov     eax, ebx            ; EAX = handle
    clc
    jmp     ma_ret
ma_badsize:
    mov     eax, E_BADSIZE
    inc     s_fail
    stc
    jmp     ma_ret
ma_hndfull:
    mov     eax, E_HNDFULL
    inc     s_fail
    stc
ma_ret:
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret
mm_alloc ENDP

; ---------------------------------------------------------------------
; mm_free - free (total control)
; in:  EBX = handle
; out: CF=0 ok / CF=1 + EAX = E_BADHND | E_LOCKED | E_CORRUPT
; preserves: EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
mm_free PROC
    push    ebx                 ; [esp]=h (caller EBX restore + handle storage)
    push    edi                 ; [esp]=caller EDI, [esp+4]=h
    push    esi                 ; [esp]=caller ESI, [esp+4]=caller EDI, [esp+8]=h
    mov     eax, ebx
    call    h_valid             ; ok: EDX=off, ECX=size, AL=order
    jnc     mf_vok
    jmp     mf_fail0
mf_vok:
    push    ecx                 ; [esp]=size, [esp+4]=ESIc, [esp+8]=EDIc, [esp+12]=h
    call    g_verify            ; EDX=off, ECX=size -> CF if corrupt
    jnc     mf_gok
    inc     s_corrupt
    mov     eax, E_CORRUPT
    stc
    jmp     mf_fail
mf_gok:
    mov     ecx, [esp+12]       ; h
    shl     ecx, 4
    mov     ebx, OFFSET handles
    movzx   eax, byte ptr [ebx+ecx+H_LOCK]
    test    al, al
    jz      mf_nolock
    mov     eax, E_LOCKED
    stc
    jmp     mf_fail
mf_nolock:
    movzx   eax, byte ptr [ebx+ecx+H_ORDER]
    mov     ecx, [esp]          ; size (body arg)
    cmp     dword ptr strategy, STRAT_FF
    je      mf_ff
    call    bd_free_body        ; clobbers EAX,ECX,EDX,EBX,ESI,EDI
    jmp     mf_bj
mf_ff:
    mov     ecx, [esp+12]       ; h
    shl     ecx, 4
    mov     eax, OFFSET handles
    mov     ecx, [eax+ecx+H_BLK]
    shr     ecx, 4              ; gran = H_BLK/16 (full block)
    call    ff_free_body
mf_bj:
    mov     ebx, [esp+12]       ; reload h (body destroyed EBX/ESI)
    call    h_release
    mov     eax, [esp]          ; size
    sub     s_use, eax
    inc     s_free
    add     esp, 4              ; pop size
    clc
    jmp     mf_pop
mf_fail0:
    inc     s_fail
    stc
    jmp     mf_pop
mf_fail:
    inc     s_fail
    add     esp, 4              ; pop size - ADD clobbers CF, so it MUST go before stc
    stc
mf_pop:
    pop     esi
    pop     edi
    pop     ebx
    ret
mm_free ENDP

; ---------------------------------------------------------------------
; mm_ffree - force free: skips guard verification (corruption recovery)
; in:  EBX = handle
; out: CF=0 ok / CF=1 + EAX = E_BADHND | E_LOCKED
; preserves: EBX, ESI, EDI, EBP
; note: locked blocks are still rejected; s_corrupt is counted because
;       the block is released without passing the canary check
; ---------------------------------------------------------------------
mm_ffree PROC
    push    ebx
    push    edi
    push    esi
    mov     eax, ebx
    call    h_valid             ; ok: EDX=off, ECX=size, AL=order
    jnc     ff_vok
    jmp     ff_fail0
ff_vok:
    push    ecx                 ; [esp]=size, [esp+4]=ESIc, [esp+8]=EDIc, [esp+12]=h
    mov     ecx, [esp+12]       ; h
    shl     ecx, 4
    mov     ebx, OFFSET handles
    movzx   eax, byte ptr [ebx+ecx+H_LOCK]
    test    al, al
    jz      ff_nolock
    mov     eax, E_LOCKED
    stc
    jmp     ff_fail
ff_nolock:
    inc     s_corrupt           ; forced release of an unverified block
    movzx   eax, byte ptr [ebx+ecx+H_ORDER]
    mov     ecx, [esp]          ; size
    cmp     dword ptr strategy, STRAT_FF
    je      ff_ff
    call    bd_free_body        ; clobbers EAX,ECX,EDX,EBX,ESI,EDI
    jmp     ff_bj
ff_ff:
    mov     ecx, [esp+12]       ; h
    shl     ecx, 4
    mov     eax, OFFSET handles
    mov     ecx, [eax+ecx+H_BLK]
    shr     ecx, 4              ; gran = H_BLK/16 (full block)
    call    ff_free_body
ff_bj:
    mov     ebx, [esp+12]       ; reload h
    call    h_release
    mov     eax, [esp]          ; size
    sub     s_use, eax
    inc     s_free
    add     esp, 4              ; pop size
    clc
    jmp     ff_pop
ff_fail0:
    inc     s_fail
    stc
    jmp     ff_pop
ff_fail:
    inc     s_fail
    add     esp, 4              ; pop size - ADD clobbers CF, so it MUST go before stc
    stc
ff_pop:
    pop     esi
    pop     edi
    pop     ebx
    ret
mm_ffree ENDP

; ---------------------------------------------------------------------
; mm_largest - largest free block in bytes (strategy-aware)
; out: EAX ; clobbers EAX, ECX, EDX
; ---------------------------------------------------------------------
mm_largest PROC
    push    ebx
    push    esi
    cmp     dword ptr strategy, STRAT_FF
    jne     ml_bd
    ; FF: the largest node in the address-ordered free list
    mov     esi, ff_head
    xor     eax, eax
mlf_walk:
    cmp     esi, NIL
    je      ml_pop
    mov     edx, pool_base
    mov     ecx, [edx+esi+8]    ; node GRAN
    shl     ecx, 4
    cmp     ecx, eax
    jbe     mlf_next
    mov     eax, ecx
mlf_next:
    mov     esi, [edx+esi]      ; FLINK
    jmp     mlf_walk
ml_bd:
    mov     ebx, ts_hi
    sub     ebx, ts_lo          ; tail span bytes (0 when empty)
    mov     ecx, MAX_ORDER+1
ml_scan:
    dec     ecx
    js      ml_ts
    mov     eax, [free_head+ecx*4]
    cmp     eax, NIL
    je      ml_scan
    mov     eax, 16
    shl     eax, cl             ; largest buddy block
    cmp     eax, ebx
    jb      ml_ts               ; the span is larger
    pop     esi
    pop     ebx
    ret
ml_ts:
    mov     eax, ebx
ml_pop:
    pop     esi
    pop     ebx
    ret
mm_largest ENDP

; ---------------------------------------------------------------------
; mm_freeram - total free bytes (strategy-aware)
; out: EAX ; preserves EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
mm_freeram PROC
    push    ebx
    push    esi
    cmp     dword ptr strategy, STRAT_FF
    jne     fr_bd
    ; FF: sum every node's GRAN*16 in the address-ordered free list
    mov     esi, ff_head
    xor     eax, eax
ffr_walk:
    cmp     esi, NIL
    je      fr_pop
    mov     edx, pool_base
    mov     ecx, [edx+esi+8]    ; node GRAN
    shl     ecx, 4
    add     eax, ecx
    mov     esi, [edx+esi]      ; FLINK
    jmp     ffr_walk
fr_bd:
    xor     eax, eax            ; total
    xor     esi, esi            ; o
fr_o:
    cmp     esi, MAX_ORDER+1
    jae     fr_done
    mov     ebx, [free_head+esi*4]
    cmp     ebx, NIL
    je      fr_next
    xor     ecx, ecx            ; block count
fr_c:
    cmp     ebx, NIL
    je      fr_cend
    mov     edx, pool_base
    lea     edx, [edx+ebx]      ; node VA
    mov     ebx, [edx]          ; FLINK -> next
    inc     ecx
    jmp     fr_c
fr_cend:
    push    eax                 ; total
    mov     edx, ecx            ; count
    mov     ecx, esi            ; cl = o
    mov     eax, 16
    shl     eax, cl             ; block size
    imul    eax, edx            ; count * size
    add     [esp], eax
    pop     eax
fr_next:
    inc     esi
    jmp     fr_o
fr_done:
    mov     ecx, ts_hi
    sub     ecx, ts_lo          ; tail span bytes
    add     eax, ecx
fr_pop:
    pop     esi
    pop     ebx
    ret
mm_freeram ENDP

; ---------------------------------------------------------------------
; mm_resize - change the requested size of an allocated block
; in:  EBX = handle, ECX = new size (1..MAX_PAYLOAD)
; out: CF=0 ok (EAX = 0 in-place / 1 moved) / CF=1 + EAX = error
; preserves: ESI, EDI, EBP
; ---------------------------------------------------------------------
mm_resize PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    mov     ebp, ecx            ; new size
    test    ebp, ebp
    jz      mr_badsize
    cmp     ebp, MAX_PAYLOAD
    ja      mr_badsize
    call    h_valid             ; EDX=off, ECX=size, AL=order
    jnc     mr_v
    jmp     mr_fail0
mr_v:
    mov     esi, edx            ; old off
    mov     edi, ecx            ; old size
    movzx   eax, al
    mov     rs_order, eax
    mov     rs_off, esi
    mov     rs_size, edi
    mov     eax, ebx
    shl     eax, 4
    mov     edx, OFFSET handles
    mov     edx, [edx+eax+H_BLK]
    mov     rs_blk, edx         ; old block bytes
    ; in-place fit (section 4.5.6): ns+12 <= H_BLK (FF: aligned up)
    mov     eax, ebp
    add     eax, 12
    cmp     dword ptr strategy, STRAT_FF
    jne     mr_need
    add     eax, 15
    and     eax, 0FFFFFFF0h
mr_need:
    cmp     eax, rs_blk
    ja      mr_move
    ; ---- in-place: zero the vacated/extended region, rewrite the tail ----
    mov     ecx, edi            ; old size
    cmp     ebp, ecx
    jbe     mr_shr
    mov     edi, pool_base
    add     edi, esi
    add     edi, 8
    add     edi, ecx            ; off+8+old
    mov     ecx, ebp
    sub     ecx, rs_size        ; grow count
    jmp     mr_z
mr_shr:
    mov     edi, pool_base
    add     edi, esi
    add     edi, 8
    add     edi, ebp            ; off+8+ns
    mov     ecx, rs_size
    sub     ecx, ebp            ; shrink count
mr_z:
    xor     eax, eax
    cld
    rep     stosb
    mov     eax, pool_base
    add     eax, esi
    add     eax, 8
    add     eax, ebp
    mov     dword ptr [eax], MAGIC_TAIL     ; new tail at +8+ns
    mov     eax, ebx
    shl     eax, 4
    mov     ecx, ebp
    mov     dword ptr handles[eax+H_SIZE], ecx
    ; stats: s_use += ns-old, s_req += ns, peak update
    mov     eax, ebp
    sub     eax, rs_size
    add     s_use, eax
    mov     eax, ebp
    add     s_req, eax
    cmp     ebp, s_peak
    jbe     mr_ipd
    mov     s_peak, ebp
mr_ipd:
    xor     eax, eax            ; 0 = in-place
    clc
    jmp     mr_ret
mr_move:
    ; locked blocks cannot move:
    mov     eax, ebx
    shl     eax, 4
    cmp     byte ptr handles[eax+H_LOCK], 0
    jne     mr_locked
    ; verify the old block before touching anything:
    mov     edx, rs_off
    mov     ecx, rs_size
    call    g_verify
    jnc     mr_mv1
    mov     eax, E_CORRUPT
    inc     s_corrupt
    stc
    jmp     mr_fail
mr_mv1:
    ; allocate the new body (it fills the same handle entry):
    mov     ebx, [esp+12]       ; reload the handle (g_verify clobbered EBX)
    mov     ecx, ebp
    push    ebp                 ; save the new size (the bodies clobber EBP)
    cmp     dword ptr strategy, STRAT_FF
    je      mr_mff
    call    bd_alloc_body
    jmp     mr_mbj
mr_mff:
    call    ff_alloc_body
mr_mbj:
    pop     ebp                 ; restore the new size
    jnc     mr_mv2
    jmp     mr_fail             ; EAX = E_NOMEM (set by the body)
mr_mv2:
    ; copy min(old, ns) payload bytes (EDX = new off); the blocks never
    ; overlap (new_off+new_blk <= old_off, or new_off >= old_off+old_blk)
    mov     edi, pool_base
    add     edi, edx
    add     edi, 8
    mov     esi, pool_base
    add     esi, rs_off
    add     esi, 8
    mov     ecx, rs_size
    cmp     ecx, ebp
    jbe     mr_c1
    mov     ecx, ebp
mr_c1:
    cld
    rep     movsb
    ; free the old body (strategy-aware; entry already points at the new block):
    mov     edx, rs_off
    mov     ecx, rs_size
    mov     eax, rs_order
    cmp     dword ptr strategy, STRAT_FF
    je      mr_mff2
    call    bd_free_body
    jmp     mr_mbj2
mr_mff2:
    mov     ecx, rs_blk         ; the OLD block granules (H_BLK now belongs
    shr     ecx, 4              ;   to the new block!)
    call    ff_free_body
mr_mbj2:
    ; flags.bit1 (resized) + stats:
    mov     eax, ebx
    shl     eax, 4
    or      byte ptr handles[eax+H_FLAGS], 2
    mov     eax, ebp
    sub     eax, rs_size
    add     s_use, eax
    mov     eax, ebp
    add     s_req, eax
    inc     s_moved
    cmp     ebp, s_peak
    jbe     mr_mv3
    mov     s_peak, ebp
mr_mv3:
    mov     eax, 1              ; 1 = moved
    clc
    jmp     mr_ret
mr_badsize:
    mov     eax, E_BADSIZE
    inc     s_fail
    stc
    jmp     mr_ret
mr_locked:
    mov     eax, E_LOCKED
    inc     s_fail
    stc
    jmp     mr_ret
mr_fail0:
    inc     s_fail
    stc
    jmp     mr_ret
mr_fail:
    inc     s_fail
    stc
mr_ret:
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret
mm_resize ENDP

; ---------------------------------------------------------------------
; mm_defrag - two-phase compaction (section 4.5.5)
; out: EAX = moved blocks, EDX = largest_free after - before
; clobbers: EAX, ECX, EDX, ESI, EDI, EBX, EBP
; ---------------------------------------------------------------------
mm_defrag PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    call    mm_largest
    mov     df_lb, eax          ; largest free before
    mov     df_moved, 0
    ; mark every handle unprocessed:
    xor     ecx, ecx
mz_um:
    mov     byte ptr df_used[ecx], 0
    inc     ecx
    cmp     ecx, MAX_HANDLES
    jb      mz_um
    call    mm_leaks
    mov     df_n, eax
    xor     ebx, ebx            ; cursor (byte offset)
    ; ---- phase 1: compact unlocked blocks in address order ----
mz_p1:
    cmp     dword ptr df_n, 0
    je      mz_ph2
    call    mz_pick
    jc      mz_ph2
    mov     byte ptr df_used[edx], 1
    dec     dword ptr df_n
    mov     eax, edx
    shl     eax, 4
    mov     ecx, OFFSET handles
    add     ecx, eax            ; entry VA
    mov     edi, [ecx+H_OFF]    ; block offset
    mov     ebp, [ecx+H_BLK]    ; block bytes (EBP survives every call below)
    cmp     byte ptr [ecx+H_LOCK], 0
    je      mz_p1u
    ; locked: skip in place, cursor jumps past it
    mov     ebx, edi
    add     ebx, ebp            ; cursor = off + blk
    jmp     mz_p1
mz_p1u:
    cmp     edi, ebx            ; off > cursor?
    jbe     mz_p1a
    mov     rs_off, edi         ; old off (for the bm_alloc bit clear)
    push    edi                 ; off
    push    ebx                 ; cursor
    push    edx                 ; h
    mov     ecx, ebp            ; blk
    mov     eax, pool_base
    mov     edi, eax
    add     edi, [esp+4]        ; dst = pool + cursor
    mov     esi, eax
    add     esi, [esp+8]        ; src = pool + off
    call    s_memmove
    pop     edx                 ; h
    pop     ebx                 ; cursor (the block's new location)
    pop     edi
    ; patch the entry and move the bm_alloc bit:
    mov     eax, edx
    shl     eax, 4
    mov     ecx, OFFSET handles
    add     ecx, eax
    mov     eax, ebx
    mov     [ecx+H_OFF], eax
    or      byte ptr [ecx+H_FLAGS], 1
    inc     df_moved
    mov     eax, rs_off
    shr     eax, 4
    mov     edx, eax
    mov     eax, OFFSET bm_alloc
    call    bit_clr             ; old granule
    mov     eax, ebx
    shr     eax, 4
    mov     edx, eax
    mov     eax, OFFSET bm_alloc
    call    bit_set             ; new granule
mz_p1a:
    add     ebx, ebp            ; cursor += blk
    jmp     mz_p1
    ; ---- phase 2: rebuild the free structures from the gaps ----
mz_ph2:
    xor     ecx, ecx
mz_um2:
    mov     byte ptr df_used[ecx], 0
    inc     ecx
    cmp     ecx, MAX_HANDLES
    jb      mz_um2
    call    mm_leaks
    mov     df_n, eax
    mov     dword ptr df_pe, 0
    cmp     dword ptr strategy, STRAT_FF
    je      mz_ff0
    ; BD: clear the lists; the gaps get carved buddy-aligned
    mov     ecx, MAX_ORDER+1
    mov     edx, OFFSET free_head
mz_ch:
    mov     dword ptr [edx], NIL
    add     edx, 4
    loop    mz_ch
    mov     edi, OFFSET bm_free
    mov     ecx, 139264/4
    xor     eax, eax
    cld
    rep     stosd
    jmp     mz_p2
mz_ff0:
    mov     eax, NIL
    mov     ff_head, eax
    mov     dff_prev, eax
mz_p2:
    cmp     dword ptr df_n, 0
    je      mz_tg
    call    mz_pick
    jc      mz_tg
    mov     byte ptr df_used[edx], 1
    dec     dword ptr df_n
    mov     ebx, edx            ; handle
    mov     df_off2, edi        ; gap end = block offset
    mov     eax, ebx
    shl     eax, 4
    mov     ecx, OFFSET handles
    add     ecx, eax
    mov     eax, [ecx+H_BLK]
    mov     df_blk2, eax        ; block bytes
    ; process the gap [df_pe, df_off2):
    cmp     dword ptr strategy, STRAT_FF
    je      mz_fnode
    mov     eax, df_pe
    mov     df_a, eax
    mov     eax, df_off2
    mov     df_e, eax
    jmp     mz_cv
mz_fnode:
    ; FF: append one free node covering [df_pe, df_off2)
    mov     eax, df_off2
    cmp     eax, df_pe
    je      mz_adv              ; empty gap: no node
    sub     eax, df_pe
    shr     eax, 4              ; GRAN
    mov     ecx, pool_base
    mov     edx, df_pe
    mov     [ecx+edx+8], eax    ; GRAN
    mov     dword ptr [ecx+edx+12], MAGIC_FREE
    mov     dword ptr [ecx+edx], NIL        ; FLINK (tail append)
    mov     eax, dff_prev
    mov     [ecx+edx+4], eax    ; BLINK = prev
    mov     ecx, dff_prev
    cmp     ecx, NIL
    je      mz_fn1
    mov     edx, pool_base
    mov     eax, df_pe
    mov     [edx+ecx], eax      ; prev.FLINK = node
    jmp     mz_fn2
mz_fn1:
    mov     eax, df_pe
    mov     ff_head, eax        ; node becomes the head
mz_fn2:
    mov     eax, df_pe
    mov     dff_prev, eax       ; node becomes the new prev
    jmp     mz_adv
mz_cv:
    mov     eax, df_a
    cmp     eax, df_e
    jae     mz_adv
    mov     ecx, MAX_ORDER+1
mz_co:
    dec     ecx
    js      mz_c0
    mov     eax, 16
    shl     eax, cl             ; sz = 16 << o
    mov     edx, eax
    dec     edx
    test    df_a, edx           ; aligned to sz?
    jnz     mz_co
    mov     eax, df_a
    add     eax, edx
    inc     eax
    cmp     eax, df_e
    ja      mz_co               ; overshoots the gap: lower order
    jmp     mz_cf
mz_c0:
    xor     ecx, ecx            ; order 0
    mov     eax, 16
mz_cf:
    mov     df_o, ecx
    mov     eax, df_a
    mov     edx, eax
    mov     al, cl
    call    push_front          ; (EDX = offset, AL = order)
    mov     eax, df_a
    shr     eax, 4
    mov     edx, eax
    mov     eax, OFFSET bm_free
    mov     ecx, df_o
    imul    ecx, ecx, 8192
    add     eax, ecx
    mov     edx, df_a
    shr     edx, 4
    call    bit_set
    mov     ecx, df_o
    mov     eax, 16
    shl     eax, cl
    add     df_a, eax
    jmp     mz_cv
mz_adv:
    mov     eax, df_off2
    add     eax, df_blk2
    mov     df_pe, eax          ; prev end = gap end + block bytes
    cmp     dword ptr df_blk2, 0
    je      mz_tl2              ; the tail gap was processed: done
    jmp     mz_p2
mz_tg:
    ; the tail gap becomes the free span (BD) or one free node (FF):
    cmp     dword ptr strategy, STRAT_FF
    je      mz_tgf
    mov     eax, df_pe
    mov     ts_lo, eax          ; the whole tail is born as the span
    mov     dword ptr ts_hi, POOL_BYTES
    jmp     mz_tl2
mz_tgf:
    mov     dword ptr df_off2, POOL_BYTES
    mov     dword ptr df_blk2, 0
    jmp     mz_fnode
mz_tl2:
    call    mm_largest
    sub     eax, df_lb          ; largest after - before
    mov     edx, eax
    mov     eax, df_moved
    add     s_moved, eax
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret

; mz_pick - find the live, unprocessed handle with the lowest H_OFF
; out: EDI = off, EDX = handle, CF=1 if none left
; clobbers: EAX, ECX, EDX, ESI, EDI
mz_pick:
    xor     esi, esi
    mov     edi, 0FFFFFFFFh     ; best off
    xor     edx, edx            ; best handle
mz_pk:
    cmp     esi, MAX_HANDLES
    jae     mz_pkd
    cmp     byte ptr df_used[esi], 0
    jne     mz_pkn
    mov     eax, esi
    shl     eax, 4
    mov     ecx, OFFSET handles
    cmp     byte ptr [ecx+eax+H_STATUS], 1
    jne     mz_pkn
    mov     eax, [ecx+eax+H_OFF]
    cmp     eax, edi
    jae     mz_pkn
    mov     edi, eax
    mov     edx, esi
mz_pkn:
    inc     esi
    jmp     mz_pk
mz_pkd:
    cmp     edi, 0FFFFFFFFh
    je      mz_pk1
    clc
    ret
mz_pk1:
    stc
    ret
mm_defrag ENDP


; ---------------------------------------------------------------------
; mm_setstrat - switch the allocation strategy (requires an empty heap)
; in:  AL = STRAT_BD / STRAT_FF
; out: CF=0 ok / CF=1 + EAX = E_BADSIZE | E_STRATBUSY
; clobbers: EAX, ECX, EDX, ESI, EDI
; ---------------------------------------------------------------------
mm_setstrat PROC
    push    esi
    push    edi
    cmp     al, STRAT_BD
    je      ss_v
    cmp     al, STRAT_FF
    je      ss_v
    mov     eax, E_BADSIZE
    stc
    jmp     ss_ret
ss_v:
    movzx   edi, al             ; strategy (survives the scan)
    ; the heap must be empty: no bm_alloc bit may be set
    mov     esi, OFFSET bm_alloc
    mov     ecx, 8192/4
ss_scan:
    cmp     dword ptr [esi], 0
    jne     ss_busy
    add     esi, 4
    dec     ecx
    jnz     ss_scan
    mov     strategy, edi
    mov     dword ptr ts_lo, POOL_BYTES     ; the tail span is empty...
    mov     dword ptr ts_hi, POOL_BYTES     ; ...until mm_defrag births it
    cmp     edi, STRAT_FF
    je      ss_ff
    ; BD: clear the lists and seed one whole-pool order-16 block
    mov     ecx, MAX_ORDER+1
    mov     edx, OFFSET free_head
ss_bi:
    mov     dword ptr [edx], NIL
    add     edx, 4
    loop    ss_bi
    mov     edi, OFFSET bm_free
    mov     ecx, 139264/4
    xor     eax, eax
    cld
    rep     stosd
    xor     edx, edx
    mov     al, MAX_ORDER
    call    push_front
    mov     eax, pool_base
    mov     dword ptr [eax+8], MAGIC_FREE
    mov     eax, OFFSET bm_free
    add     eax, MAX_ORDER*8192
    xor     edx, edx
    call    bit_set
    clc
    jmp     ss_ret
ss_ff:
    call    ff_rebuild
    clc
ss_ret:
    pop     edi
    pop     esi
    ret
ss_busy:
    mov     eax, E_STRATBUSY
    stc
    jmp     ss_ret
mm_setstrat ENDP

        END
