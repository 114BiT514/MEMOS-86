; =====================================================================
; MEMOS-86 - src/mm_core.asm - total-control API + buddy core [TASK M1-1/2]
; ---------------------------------------------------------------------
; Exports: mm_init, mm_alloc, mm_free, mm_ffree, mm_largest, mm_freeram
;          pool_base, free_head, bit_test, bit_set, bit_clr
; Internals: push_front, unlink, bd_alloc_body, bd_free_body
; CLOBBER NOTE: unlink / push_front destroy ESI and EDI (they use them as
; node pointers) - every caller reloads what it needs afterwards.
; Strategy dispatch (mm_setstrat / ff_*) is wired at M5; M1 is BD only.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  mm_init, mm_alloc, mm_free, mm_ffree, mm_largest, mm_freeram, pool_base
PUBLIC  free_head, bit_test, bit_set, bit_clr, strategy
EXTERN  handles:BYTE, bm_alloc:BYTE, bm_free:BYTE
EXTERN  s_alloc:DWORD, s_free:DWORD, s_fail:DWORD, s_corrupt:DWORD
EXTERN  s_use:DWORD, s_peak:DWORD, s_req:DWORD
EXTERN  h_init:PROC, h_take:PROC, h_release:PROC, h_valid:PROC
EXTERN  g_verify:PROC
EXTERN  s_poolalloc:PROC

.DATA
pool_base       DD ?                    ; VirtualAlloc base of the 1MB pool
strategy        DD ?                    ; STRAT_BD / STRAT_FF (dispatch at M5)
free_head       DD 17 DUP(?)            ; per-order free list heads (offsets)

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
    ; seed one whole-pool free block: offset 0, order MAX_ORDER:
    xor     edx, edx
    mov     al, MAX_ORDER
    call    push_front
    mov     eax, pool_base
    mov     dword ptr [eax+8], MAGIC_FREE
    ; bm_free[MAX_ORDER] bit 0:
    mov     eax, OFFSET bm_free
    add     eax, MAX_ORDER*8192
    xor     edx, edx
    call    bit_set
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
    call    bd_alloc_body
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
    call    bd_free_body        ; clobbers EAX,ECX,EDX,EBX,ESI,EDI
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
    call    bd_free_body        ; clobbers EAX,ECX,EDX,EBX,ESI,EDI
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
; mm_largest - largest free block in bytes
; out: EAX ; clobbers EAX, ECX
; ---------------------------------------------------------------------
mm_largest PROC
    mov     ecx, MAX_ORDER+1
ml_scan:
    dec     ecx
    js      ml_none
    mov     eax, [free_head+ecx*4]
    cmp     eax, NIL
    je      ml_scan
    mov     eax, 16
    shl     eax, cl             ; cl = order
    ret
ml_none:
    xor     eax, eax
    ret
mm_largest ENDP

; ---------------------------------------------------------------------
; mm_freeram - total free bytes across all orders
; out: EAX ; preserves EBX, ESI, EDI, EBP
; ---------------------------------------------------------------------
mm_freeram PROC
    push    ebx
    push    esi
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
    pop     esi
    pop     ebx
    ret
mm_freeram ENDP

        END
