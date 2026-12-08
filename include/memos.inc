; ============ MEMOS.INC - global constants (single source of truth) ============
; IA-32 / Win32 edition (v2.0). Pool is 1MB obtained via VirtualAlloc.
GRAN             EQU 16           ; granule size (bytes)
POOL_BYTES       EQU 00100000h    ; pool size: 1MB (2^20)
POOL_GRAN        EQU 65536        ; granule count
MIN_ORDER        EQU 0            ; block = 2^(order+4) bytes
MAX_ORDER        EQU 16           ; max block = 2^20 = 1MB (whole pool)
MAX_PAYLOAD      EQU 0FFFF4h      ; POOL_BYTES - 12 (header+tail)
MAX_HANDLES      EQU 256

MAGIC_ALLOC      EQU 0A55AA55Ah   ; allocated block magic (dword)
MAGIC_FREE       EQU 05DD55DD5h   ; free block magic (dword, diagnostic)
MAGIC_TAIL       EQU 0C3C3C3C3h   ; tail canary (dword)
NIL              EQU 0FFFFFFFFh

; handle table entry offsets (16 bytes each)
H_STATUS         EQU 0            ; 00=free slot 01=used
H_LOCK           EQU 1
H_ORDER          EQU 2            ; BD: order 0..16, FF: 0FFh
H_FLAGS          EQU 3            ; bit0=moved bit1=resized
H_OFF            EQU 4            ; dword: pool offset
H_SIZE           EQU 8            ; dword: requested bytes
H_BLK            EQU 12           ; dword: block bytes
HENT             EQU 16

; error codes returned in EAX with CF set
E_NOMEM          EQU 1
E_BADHND         EQU 2
E_LOCKED         EQU 3
E_CORRUPT        EQU 4
E_HNDFULL        EQU 5
E_BADSIZE        EQU 6
E_UNLOCKFLOW     EQU 7
E_STRATBUSY      EQU 8
E_DOSMEM         EQU 9

STRAT_BD         EQU 0
STRAT_FF         EQU 1

; screen layout (console, 80 cols recommended, height >= 25)
ROW_HUD          EQU 0            ; HUD rows 0-1
ROW_MAP          EQU 2            ; map rows 2-17: 64 cols x 16 rows
MAP_ROWS         EQU 16
MAP_COLS         EQU 64
CELL_GRAN        EQU 64           ; granules per map cell (1KB span)
ROW_LEG          EQU 18
ROW_CON          EQU 20           ; console rows 20-24
CON_ROWS         EQU 5

ATTR_FREE        EQU 07h
ATTR_ALLOC       EQU 0Bh
ATTR_LOCK        EQU 0Eh
ATTR_CORRUPT     EQU 0CFh         ; white on red (Win32 console has no blink)
