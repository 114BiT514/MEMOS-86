; =====================================================================
; src/strategy_ff.asm - first-fit strategy body (L1)         [TASK M5-3]
; ---------------------------------------------------------------------
; Free list: address-ascending doubly linked, nodes inline in the free
; blocks: [FLINK dd][BLINK dd][GRAN dd][MAGIC_FREE dd] (GRAN = block
; bytes / 16). Allocated blocks share the BD head/tail layout (payload
; at +8), so g_verify / mm_check work unchanged; the block size lives
; in the handle table (H_BLK = gran*16).
; Bodies (section 4.5.3/4.5.4):
;   ff_alloc_body(EBX=h, ECX=size)  -> EDX=off, AL=0FFh / STC+E_NOMEM
;   ff_free_body(EDX=off, ECX=size) -> ordered insert + adjacent merges
;   ff_rebuild                      -> whole-pool free node (empty heap)
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  ff_head, ff_alloc_body, ff_free_body, ff_rebuild
EXTERN  pool_base:DWORD, bm_alloc:BYTE, handles:BYTE
EXTERN  bit_set:PROC, bit_clr:PROC

.DATA
ff_head         DD NIL              ; first free block offset (NIL = none)

.CODE
; ---------------------------------------------------------------------
; ff_alloc_body - first-fit allocation
; in:  EBX = handle, ECX = requested size (validated)
; out: CF=0: EDX = off, AL = 0FFh (handle entry filled by this body)
;      CF=1: EAX = E_NOMEM
; clobbers: EAX, ECX, EDX, ESI, EDI, EBP
; ---------------------------------------------------------------------
ff_alloc_body PROC
    push    ebx                 ; [esp+16] = handle (after 5 pushes)
    push    esi                 ; cur node offset
    push    edi                 ; prev node offset
    push    ebp                 ; need_gran
    push    ecx                 ; [esp] = size
    mov     ebx, ecx            ; EBX = size (kept for the carve)
    lea     eax, [ecx+12+15]
    and     eax, 0FFFFFFF0h
    shr     eax, 4
    mov     ebp, eax            ; need_gran = ceil((size+12)/16)
    ; first fit: walk the address-ascending list
    mov     esi, ff_head
    mov     edi, NIL            ; prev = none (0 is a VALID node offset!)
ffa_scan:
    cmp     esi, NIL
    je      ffa_nomem
    mov     eax, pool_base
    cmp     dword ptr [eax+esi+8], ebp      ; node.GRAN >= need_gran?
    jae     ffa_found
    mov     edi, esi            ; prev = cur
    mov     esi, [eax+esi]      ; cur = node.FLINK
    jmp     ffa_scan
ffa_found:
    mov     eax, pool_base
    mov     ecx, [eax+esi+8]    ; node GRAN
    mov     edx, [eax+esi]      ; next offset
    cmp     ecx, ebp
    je      ffa_take            ; exact fit: unlink the node
    ja      ffa_split           ; split: remainder replaces the node
    jmp     ffa_take
ffa_split:
    ; remainder node at esi + need_gran*16 keeps cur's list position:
    mov     eax, ebp
    shl     eax, 4
    add     eax, esi            ; EAX = remainder offset
    mov     ecx, pool_base
    mov     [ecx+eax], edx      ; rem.FLINK = next
    mov     [ecx+eax+4], edi    ; rem.BLINK = prev
    mov     ecx, [ecx+esi+8]    ; node GRAN
    sub     ecx, ebp
    mov     edx, pool_base
    mov     [edx+eax+8], ecx    ; rem.GRAN = node GRAN - need_gran
    mov     dword ptr [edx+eax+12], MAGIC_FREE
    ; relink prev/next around the remainder:
    cmp     edi, NIL
    je      ffs_h
    mov     edx, pool_base
    mov     [edx+edi], eax      ; prev.FLINK = rem
    jmp     ffs_n
ffs_h:
    mov     ff_head, eax        ; remainder becomes the list head
ffs_n:
    mov     edx, pool_base
    mov     edx, [edx+esi]      ; next (the node is still intact here)
    cmp     edx, NIL
    je      ffs_d
    mov     ecx, pool_base
    mov     [ecx+edx+4], eax    ; next.BLINK = rem
ffs_d:
    mov     edx, esi            ; allocated block offset = node
    jmp     ffa_carve
ffa_take:
    ; unlink the whole node: prev.FLINK = next, next.BLINK = prev
    cmp     edi, NIL
    je      ffa_t1
    mov     [eax+edi], edx
    jmp     ffa_t2
ffa_t1:
    mov     ff_head, edx
ffa_t2:
    cmp     edx, NIL
    je      ffa_t3
    mov     [eax+edx+4], edi
ffa_t3:
    mov     edx, esi            ; block offset = node
ffa_carve:
    ; carve the allocated block at EDX: head + zeroed payload + tail + pad
    mov     eax, pool_base
    mov     dword ptr [eax+edx], MAGIC_ALLOC
    mov     eax, [esp+16]       ; handle (saved EBX)
    mov     ecx, pool_base
    mov     [ecx+edx+4], eax    ; handle backref at block+4
    mov     edi, ecx
    add     edi, edx
    add     edi, 8              ; payload start
    mov     ecx, ebx            ; size
    xor     eax, eax
    cld
    rep     stosb               ; zero payload
    mov     eax, pool_base
    add     eax, edx
    add     eax, 8
    add     eax, ebx
    mov     dword ptr [eax], MAGIC_TAIL
    ; padding: need_gran*16 - 12 - size bytes after the tail
    mov     eax, ebp
    shl     eax, 4
    sub     eax, 12
    sub     eax, ebx
    mov     edi, pool_base
    add     edi, edx
    add     edi, 12
    add     edi, ebx
    mov     ecx, eax
    xor     eax, eax
    rep     stosb
    ; mark bm_alloc at the block's first granule:
    mov     eax, OFFSET bm_alloc
    shr     edx, 4
    call    bit_set
    ; fill the handle entry (H_ORDER = 0FFh marks an FF block):
    mov     eax, [esp+16]       ; handle
    shl     eax, 4
    mov     edi, OFFSET handles
    add     edi, eax
    mov     byte ptr [edi+H_STATUS], 1
    mov     byte ptr [edi+H_LOCK], 0
    mov     byte ptr [edi+H_ORDER], 0FFh
    mov     byte ptr [edi+H_FLAGS], 0
    mov     eax, ebx            ; requested size
    mov     [edi+H_SIZE], eax
    mov     eax, ebp
    shl     eax, 4              ; blk = gran * 16
    mov     [edi+H_BLK], eax
    mov     [edi+H_OFF], esi    ; block offset
    ; return EDX = off, AL = 0FFh
    mov     edx, esi
    mov     eax, 0FFh
    add     esp, 4              ; discard the size slot
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    clc
    ret
ffa_nomem:
    mov     eax, E_NOMEM
    add     esp, 4
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    stc
    ret
ff_alloc_body ENDP

; ---------------------------------------------------------------------
; ff_free_body - ordered insert + adjacent merges
; in:  EDX = block offset, ECX = block granules (H_BLK/16 - the FULL
;      block; sizing from the requested bytes would leak the slack of a
;      shrunk-then-moved block. The caller must snapshot the gran BEFORE
;      any reallocation, because mm_resize's move path reuses the handle
;      entry for the new block.)
; clobbers: EAX, ECX, EDX, ESI, EDI, EBP
; ---------------------------------------------------------------------
ff_free_body PROC
    push    ebx
    push    esi
    push    edi
    push    ebp
    mov     ebp, ecx            ; gran
    ; write the free node at EDX:
    mov     eax, pool_base
    mov     dword ptr [eax+edx+8], ebp      ; GRAN
    mov     dword ptr [eax+edx+12], MAGIC_FREE
    ; ordered insert: find prev/next by address
    mov     esi, ff_head        ; cur
    mov     edi, NIL            ; prev = none (0 is a VALID node offset!)
ff_scan:
    cmp     esi, NIL
    je      ff_ins
    cmp     esi, edx            ; address order: first node >= off
    jae     ff_ins
    mov     edi, esi            ; prev = cur
    mov     eax, pool_base
    mov     esi, [eax+esi]      ; cur = node.FLINK
    jmp     ff_scan
ff_ins:
    mov     eax, pool_base
    mov     [eax+edx], esi      ; node.FLINK = cur
    mov     [eax+edx+4], edi    ; node.BLINK = prev
    cmp     edi, NIL
    je      ff_i1
    mov     [eax+edi], edx      ; prev.FLINK = node
    jmp     ff_i2
ff_i1:
    mov     ff_head, edx
ff_i2:
    cmp     esi, NIL
    je      ff_m0
    mov     [eax+esi+4], edx    ; cur.BLINK = node
ff_m0:
    ; merge with next: off + gran*16 == cur?
    mov     eax, ebp
    shl     eax, 4
    add     eax, edx            ; end address
    cmp     esi, NIL
    je      ff_m1
    cmp     eax, esi
    jne     ff_m1
    mov     eax, pool_base
    mov     ecx, [eax+esi+8]    ; next GRAN
    add     [eax+edx+8], ecx    ; node.GRAN += next.GRAN
    mov     ecx, [eax+esi]      ; next.FLINK
    mov     [eax+edx], ecx      ; node.FLINK = next.FLINK
    cmp     ecx, NIL
    je      ff_m1
    mov     [eax+ecx+4], edx    ; nextnext.BLINK = node
ff_m1:
    ; merge with prev: prev + prev.GRAN*16 == off?
    cmp     edi, NIL
    je      ff_clr
    mov     eax, pool_base
    mov     ecx, [eax+edi+8]    ; prev GRAN
    shl     ecx, 4
    add     ecx, edi            ; prev end address
    cmp     ecx, edx
    jne     ff_clr
    mov     ecx, [eax+edx+8]    ; node GRAN
    add     [eax+edi+8], ecx    ; prev.GRAN += node.GRAN
    mov     ecx, [eax+edx]      ; node FLINK
    mov     [eax+edi], ecx      ; prev.FLINK = node.FLINK
    cmp     ecx, NIL
    je      ff_clr
    mov     [eax+ecx+4], edi    ; next.BLINK = prev
ff_clr:
    ; clear the bm_alloc bit at off/16:
    mov     eax, OFFSET bm_alloc
    shr     edx, 4
    call    bit_clr
    pop     ebp
    pop     edi
    pop     esi
    pop     ebx
    ret
ff_free_body ENDP

; ---------------------------------------------------------------------
; ff_rebuild - reset the free list to one whole-pool block (empty heap)
; clobbers: EAX
; ---------------------------------------------------------------------
ff_rebuild PROC
    mov     eax, pool_base
    mov     dword ptr [eax], NIL            ; FLINK
    mov     dword ptr [eax+4], NIL          ; BLINK
    mov     dword ptr [eax+8], POOL_BYTES / 16   ; GRAN
    mov     dword ptr [eax+12], MAGIC_FREE
    mov     ff_head, 0
    ret
ff_rebuild ENDP

        END
