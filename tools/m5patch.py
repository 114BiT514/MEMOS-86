# -*- coding: utf-8 -*-
# One-shot patch: replace mm_defrag with the handle-table-driven version,
# fix the .DATA scratch vars, and drop the temporary debug probes.
import io

p = 'src/mm_core.asm'
s = io.open(p, encoding='utf-8', errors='replace').read()

i1 = s.find('mm_defrag PROC')
i2 = s.find('mm_defrag ENDP')
i2 = s.find('\n', i2) if i2 > 0 else -1
assert i1 > 0 and i2 > i1, 'markers not found'

new = u'''mm_defrag PROC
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
    mov     eax, [ecx+H_BLK]    ; block bytes
    cmp     byte ptr [ecx+H_LOCK], 0
    je      mz_p1u
    ; locked: skip in place, cursor jumps past it
    add     eax, edi            ; blk + off
    mov     ebx, eax
    jmp     mz_p1
mz_p1u:
    cmp     edi, ebx            ; off > cursor?
    jbe     mz_p1a
    mov     rs_off, edi         ; old off (for the bm_alloc bit clear)
    push    eax                 ; blk
    push    edi                 ; off
    push    ebx                 ; cursor
    push    edx                 ; h
    mov     ecx, [esp+12]       ; blk
    mov     eax, pool_base
    mov     edi, eax
    add     edi, [esp+4]        ; dst = pool + cursor
    mov     esi, eax
    add     esi, [esp+8]        ; src = pool + off
    call    s_memmove
    pop     edx                 ; h
    pop     ebx                 ; cursor (the block's new location)
    pop     edi
    pop     eax                 ; blk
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
    jmp     mz_p1a
mz_p1a:
    add     ebx, eax            ; cursor += blk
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
    mov     df_off2, POOL_BYTES
    mov     dword ptr df_blk2, 0
    mov     eax, df_pe
    mov     df_a, eax
    mov     eax, POOL_BYTES
    mov     df_e, eax
    jmp     mz_cv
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
'''

s = s[:i1] + new + s[i2:]

# .DATA: drop df_g2 and the debug bytes, add the new scratch vars
s = s.replace(u'df_g2           DD ?                    ;   gap end granule\n', u'')
s = s.replace(u'df_dbg          DB "*"\n', u'')
s = s.replace(u'df_dbg2         DB "."\n', u'')
s = s.replace(u'df_lb           DD ?                    ;   largest free before',
             u'df_lb           DD ?                    ;   largest free before\n'
             u'df_n            DD ?                    ;   live blocks left to process\n'
             u'df_pe           DD ?                    ;   previous block end (bytes)\n'
             u'df_off2         DD ?                    ;   current gap end (bytes)\n'
             u'df_blk2         DD ?                    ;   current block bytes\n'
             u'df_used         DB 256 DUP(0)           ;   per-handle processed flags')
# drop the probe-only EXTERNs
s = s.replace(u'EXTERN  s_print:PROC, s_dec:PROC\n', u'')

io.open(p, 'w', encoding='utf-8').write(s)
print('mm_defrag rewritten')
