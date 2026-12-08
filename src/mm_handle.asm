; =====================================================================
; src/mm_handle.asm - handle table (M1 temporary implementation) [TASK M1-2]
; ---------------------------------------------------------------------
; M2-1 will keep the interface (h_take/h_release/h_valid + mm_lock/
; mm_unlock) and refine internals. h_init zeroes the table.
; =====================================================================
        .386
        .MODEL  FLAT
        OPTION  CASEMAP:NONE

        INCLUDE memos.inc
        INCLUDE win32.inc

PUBLIC  h_init, h_take, h_release, h_valid, handles

.DATA
handles         DB MAX_HANDLES*HENT DUP(?)   ; 256 entries x 16 bytes

.CODE
; ---------------------------------------------------------------------
; h_init - zero the whole handle table
; clobbers: EAX, ECX, EDI
; ---------------------------------------------------------------------
h_init PROC
    mov     edi, OFFSET handles
    mov     ecx, MAX_HANDLES*HENT/4
    xor     eax, eax
    cld
    rep     stosd
    ret
h_init ENDP

; ---------------------------------------------------------------------
; h_take - allocate a free handle slot
; out: EAX = handle (0..255) or 0FFFFFFFFh if table full
; clobbers: EAX, ECX, EDX
; NOTE: the status byte of slot h lives at handles + h*HENT + H_STATUS -
; the scan must stride HENT (16) bytes per slot, NOT one byte.
; ---------------------------------------------------------------------
h_take PROC
    mov     edx, OFFSET handles
    xor     eax, eax            ; h = 0
ht_scan:
    cmp     eax, MAX_HANDLES
    jae     ht_full
    mov     ecx, eax
    shl     ecx, 4              ; ecx = h * HENT
    cmp     byte ptr [edx+ecx+H_STATUS], 0
    je      ht_found
    inc     eax
    jmp     ht_scan
ht_found:
    mov     ecx, eax
    shl     ecx, 4
    mov     byte ptr [edx+ecx+H_STATUS], 1
    ret
ht_full:
    mov     eax, NIL
    ret
h_take ENDP

; ---------------------------------------------------------------------
; h_release - free a handle slot (zero the whole entry)
; in: EBX = handle
; clobbers: EAX, ECX
; ---------------------------------------------------------------------
h_release PROC
    cmp     ebx, MAX_HANDLES
    jae     hr_ret
    mov     ecx, ebx
    shl     ecx, 4
    mov     eax, OFFSET handles
    mov     byte ptr [eax+ecx+H_STATUS], 0
    mov     byte ptr [eax+ecx+H_LOCK], 0
    mov     byte ptr [eax+ecx+H_ORDER], 0
    mov     byte ptr [eax+ecx+H_FLAGS], 0
    mov     dword ptr [eax+ecx+H_OFF], 0
    mov     dword ptr [eax+ecx+H_SIZE], 0
    mov     dword ptr [eax+ecx+H_BLK], 0
hr_ret:
    ret
h_release ENDP

; ---------------------------------------------------------------------
; h_valid - validate handle, fetch its block info
; in:  EBX = handle
; out: CF=0: EDX = off, ECX = size, AL = order
;      CF=1: EAX = E_BADHND
; clobbers: EAX, ECX, EDX
; ---------------------------------------------------------------------
h_valid PROC
    cmp     ebx, MAX_HANDLES
    jae     hv_bad
    mov     eax, OFFSET handles
    mov     ecx, ebx
    shl     ecx, 4
    add     eax, ecx            ; entry VA
    cmp     byte ptr [eax+H_STATUS], 1
    jne     hv_bad
    mov     edx, [eax+H_OFF]
    mov     ecx, [eax+H_SIZE]
    mov     al, [eax+H_ORDER]
    clc
    ret
hv_bad:
    mov     eax, E_BADHND
    stc
    ret
h_valid ENDP

        END
