; ============================================================
; piper.asm — x86-64 Linux (NASM syntax)
; A stdin→stdout pipe forwarder with throughput stats.
; Build:  nasm -f elf64 piper.asm -o piper.o
;         ld piper.o -o piper
; Usage:  cat bigfile | ./piper
; ============================================================

BITS 64

; ---------- syscall numbers ----------
%define SYS_read           0
%define SYS_write          1
%define SYS_sigaction     13
%define SYS_clock_gettime 228
%define SYS_signal         48
%define SYS_exit          60

; ---------- constants ----------
%define STDIN_FILENO       0
%define STDOUT_FILENO      1
%define STDERR_FILENO      2
%define CLOCK_MONOTONIC    1
%define SIGINT             2
%define SIGTERM           15
%define SIGPIPE           13
%define SIG_IGN            1
%define EINTR              4
%define EPIPE             32

section .bss
    align 8
    g_terminate:   resd  1          ; volatile sig_atomic_t
    g_bytes:       resq  1          ; unsigned long long
    g_lines:       resq  1          ; unsigned long long
    g_start_sec:   resq  1          ; timespec.tv_sec
    g_start_nsec:  resq  1          ; timespec.tv_nsec
    buf:           resb  65536      ; I/O buffer
    strbuf:        resb  64         ; temp for number formatting

section .data
    align 8
    stats_hdr:     db 10, "--- piper stats ---", 10
    .len_hdr:      equ $ - stats_hdr

    lbl_bytes:     db "bytes:      "
    .len_bytes:    equ $ - lbl_bytes

    lbl_lines:     db "lines:      "
    .len_lines:    equ $ - lbl_lines

    lbl_time:      db "time:       "
    .len_time:     equ $ - lbl_time

    lbl_tp:        db "throughput: "
    .len_tp:       equ $ - lbl_tp

    suf_sec:       db " s", 10
    .len_suf_sec:  equ $ - suf_sec

    suf_bs:        db " B/s", 10
    .len_suf_bs:   equ $ - suf_bs

    err_read:      db "piper: read", 10
    .len_err_read: equ $ - err_read

    err_write:     db "piper: write", 10
    .len_err_write: equ $ - err_write

; ---------- floating-point constants (SSE) ----------
align 16
    dq_one:        dq 1.0
    dq_1e9:        dq 1e9
    dq_1000:       dq 1000.0
    dq_100:        dq 100.0
    dq_0:          dq 0.0

section .text
global _start

; ============================================================
; Signal handler — sets g_terminate = 1
; ============================================================
handle_signal:
    mov  dword [g_terminate], 1
    ret

; ============================================================
; _start — entry point
; ============================================================
_start:
    push rbp
    mov  rbp, rsp

    ; ---- init globals ----
    xor  eax, eax
    mov  dword [g_terminate], eax
    mov  qword [g_bytes],     0
    mov  qword [g_lines],     0

    ; ---- signal(SIGPIPE, SIG_IGN) ----
    mov  edi, SIGPIPE
    mov  esi, SIG_IGN
    mov  eax, SYS_signal
    syscall

    ; ---- sigaction for SIGINT and SIGTERM ----
    ; struct sigaction { handler(8), flags(8), restorer(8), mask(8) }
    ; Build sigaction struct on the stack
    sub  rsp, 32
    mov  qword [rbp-32],   rel handle_signal - 200000000  ; approx, see note below
    ; Actually let's use the real address:
    lea  rax, [handle_signal]
    mov  qword [rbp-32],   rax
    xor  qword [rbp-24],   0   ; sa_flags
    xor  qword [rbp-16],   0   ; sa_restorer
    xor  qword [rbp-8],    0   ; sa_mask (empty)

    ; sigaction(SIGINT, &sa, NULL)
    mov  edi, SIGINT
    lea  rsi, [rbp-32]
    xor  edx, edx
    mov  eax, SYS_sigaction
    syscall

    ; sigaction(SIGTERM, &sa, NULL)
    mov  edi, SIGTERM
    lea  rsi, [rbp-32]
    xor  edx, edx
    mov  eax, SYS_sigaction
    syscall

    add  rsp, 32

    ; ---- clock_gettime(CLOCK_MONOTONIC, &g_start) ----
    ; timespec = { tv_sec (8), tv_nsec (8) }
    lea  rax, [g_start_sec]
    mov  rdi, CLOCK_MONOTONIC
    mov  rsi, rax
    mov  eax, SYS_clock_gettime
    syscall

    ; =================== main loop ===================
.loop:
    cmp  dword [g_terminate], 0
    jne  .done

    ; read(STDIN_FILENO, buf, 65536)
    lea  rax, [buf]
    mov  edi, STDIN_FILENO
    mov  rsi, rax
    mov  edx, 65536
    mov  eax, SYS_read
    syscall

    ; n is in rax
    mov  rcx, rax            ; n

    cmp  rcx, 0
    jl   .read_err
    je   .done               ; EOF

.read_err:
    cmp  rcx, 0
    jg   .skip_read_err
    ; check errno
    call get_errno
    cmp  eax, EINTR
    je   .loop
    ; perror("piper: read")
    lea  rdi, [STDERR_FILENO]
    mov  rdi, STDERR_FILENO
    lea  rsi, [err_read]
    mov  rdx, .len_err_read
    mov  eax, SYS_write
    syscall
    jmp  .done
.skip_read_err:
    ; (unreachable, n < 0 handled above)

    ; ---- write loop ----
    xor  r8, r8              ; written = 0

.write_loop:
    cmp  r8, rcx
    jge  .after_write

    lea  rax, [buf]
    add  rax, r8
    mov  rdi, STDOUT_FILENO
    mov  rsi, rax
    mov  rdx, rcx
    sub  rdx, r8
    mov  eax, SYS_write
    syscall

    mov  r9, rax            ; w
    cmp  r9, 0
    jge  .w_ok
    ; w < 0: check errno
    call get_errno
    cmp  eax, EINTR
    je   .write_loop
    cmp  eax, EPIPE
    je   .epipe
    lea  rsi, [err_write]
    mov  rdi, STDERR_FILENO
    mov  rdx, .len_err_write
    mov  eax, SYS_write
    syscall
    jmp  .done
.w_ok:
    add  r8, r9
    jmp  .write_loop

.epipe:
    mov  dword [g_terminate], 1
    jmp  .done

.after_write:
    ; ---- count bytes and lines ----
    add  qword [g_bytes], r8

    ; count newlines
    lea  rax, [buf]
    xor  rcx, rcx           ; i = 0
.count_nl:
    cmp  rcx, r8
    jge  .count_done
    cmp  byte [rax+rcx], 10
    je   .is_nl
    inc  rcx
    jmp  .count_nl
.is_nl:
    inc  qword [g_lines]
    inc  rcx
    jmp  .count_nl
.count_done:

    jmp  .loop

.done:
    ; ---- print_stats ----
    call print_stats

    ; ---- exit(0) ----
    xor  edi, edi
    mov  eax, SYS_exit
    syscall

; ============================================================
; get_errno — helper to retrieve errno from TLS
; Returns: eax = errno
; ============================================================
get_errno:
    mov  rax, fs:[0x28]     ; TCB (x86-64 Linux)
    mov  eax, [rax+0x8]     ; TCB->errno (or rax-8 on glibc)
    ; glibc stores errno at fs:0x8 via r14, but via TCB it's at tcb+0x8
    ; Actually: __errno_location() returns r14 value in newer glibc
    ; Safe way:
    mov  eax, r14
    add  rax, 8
    mov  eax, [rax]
    ret

; ============================================================
; print_stats — format and write stats to stderr
; ============================================================
print_stats:
    push rbp
    push r12
    push r13
    push r14
    push r15

    ; ---- get end time ----
    lea  r14, [rsp-16]      ; local timespec (32 bytes, over-allocate)
    sub  rsp, 16
    mov  rdi, CLOCK_MONOTONIC
    mov  rsi, r14
    mov  eax, SYS_clock_gettime
    syscall

    ; end.tv_sec  = [r14]
    ; end.tv_nsec = [r14+8]
    mov  r12, [r14]         ; end.tv_sec
    mov  r13, [r14+8]       ; end.tv_nsec
    add  rsp, 16

    ; ---- elapsed = (end.tv_sec - start.tv_sec) * 1e9 + (end.tv_nsec - start.tv_nsec) ----
    sub  r12, [g_start_sec]
    sub  r13, [g_start_nsec]

    ; Convert to double: elapsed = (r12 * 1e9 + r13) / 1e9
    ; Simpler: compute total_ns as a double
    ; total_ns = r12 * 1e9 + r13
    ; But r12 and r13 are 64-bit; for typical short runs this is fine.
    ; Use SSE:
    cvtsi2sd  xmm0, rsi     ; we'll redo this properly below
    ; Actually let's use a cleaner approach:
    ; elapsed_sec = (r12) + r13/1e9   (since r12 is already seconds)
    cvtsi2sd  xmm0, r12     ; seconds part as double
    cvtsi2sd  xmm1, r13     ; nanosec part as double
    movsd   xmm2, [dq_1e9]
    divsd   xmm1, xmm2      ; r13 / 1e9
    addsd   xmm0, xmm1      ; elapsed = r12 + r13/1e9
    movsd   [rsp-8], xmm0  ; store elapsed for later

    ; ---- print header ----
    lea  rsi, [stats_hdr]
    mov  rdi, STDERR_FILENO
    mov  rdx, .len_hdr
    mov  eax, SYS_write
    syscall

    ; ---- "bytes:      %llu\n" ----
    lea  rsi, [lbl_bytes]
    mov  rdx, .len_bytes
    mov  rdi, STDERR_FILENO
    mov  eax, SYS_write
    syscall

    mov  rsi, [g_bytes]
    call ull_to_str          ; eax = len, string in strbuf
    mov  rdi, STDERR_FILENO
    mov  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    ; newline
    mov  al, 10
    mov  rdi, STDERR_FILENO
    lea  rsi, [nl_byte]
    mov  rdx, 1
    mov  eax, SYS_write
    syscall

    ; ---- "lines:      %llu\n" ----
    lea  rsi, [lbl_lines]
    mov  rdx, .len_lines
    mov  rdi, STDERR_FILENO
    mov  eax, SYS_write
    syscall

    mov  rsi, [g_lines]
    call ull_to_str
    mov  rdi, STDERR_FILENO
    mov  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    mov  rdi, STDERR_FILENO
    lea  rsi, [nl_byte]
    mov  rdx, 1
    mov  eax, SYS_write
    syscall

    ; ---- "time:       %.3f s\n" ----
    lea  rsi, [lbl_time]
    mov  rdx, .len_time
    mov  rdi, STDERR_FILENO
    mov  eax, SYS_write
    syscall

    ; format elapsed to 3 decimal places
    movsd  xmm0, [rsp-8]   ; load elapsed
    call double_to_str3    ; eax = len, strbuf holds "123.456"
    mov  rdi, STDERR_FILENO
    mov  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    lea  rsi, [suf_sec]
    mov  rdx, .len_suf_sec
    mov  rdi, STDERR_FILENO
    mov  eax, SYS_write
    syscall

    ; ---- "throughput: %.2f B/s\n" ----
    lea  rsi, [lbl_tp]
    mov  rdx, .len_tp
    mov  rdi, STDERR_FILENO
    mov  eax, SYS_write
    syscall

    ; rate = g_bytes / elapsed
    mov  rsi, [g_bytes]
    cvtsi2sd xmm1, rsi
    movsd  xmm0, [rsp-8]   ; elapsed
    cmpsd  xmm0, [dq_0]
    jbe  .zero_rate
    divsd  xmm1, xmm0      ; rate = bytes / elapsed
.zero_rate:
    call double_to_str2    ; 2 decimal places
    mov  rdi, STDERR_FILENO
    mov  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    lea  rsi, [suf_bs]
    mov  rdx, .len_suf_bs
    mov  rdi, STDERR_FILENO
    mov  eax, SYS_write
    syscall

    add  rsp, 8           ; clean up stored elapsed
    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    ret

; ============================================================
; ull_to_str — convert 64-bit unsigned int to decimal string
; Input:  rsi = value
; Output: string in [strbuf], eax = length (excluding null)
; Clobbers: rcx, rdx, r8, r9, r10, r11
; ============================================================
ull_to_str:
    push rbp
    push r12
    push r13

    lea  r12, [strbuf+63]  ; end of buffer
    mov  byte [r12], 0
    mov  r13, r12
    xor  rcx, rcx          ; digit count

    ; Handle zero
    cmp  rsi, 0
    je   .zero

.digits:
    xor  rdx, rdx
    mov  r8, 10
    div  rdx, r8
    ; Actually: rsi / 10 → quotient in rsi, remainder in rdx
    mov  rax, rsi
    xor  rdx, rdx
    mov  r8, 10
    div  r8
    ; rax = quotient, rdx = remainder
    add  dl, '0'
    dec  r13
    mov  [r13], dl
    inc  rcx
    mov  rsi, rax
    test rax, rax
    jnz  .digits

    jmp  .done

.zero:
    dec  r13
    mov  byte [r13], '0'
    inc  rcx

.done:
    lea  rax, [r13]        ; eax = pointer, but we need length
    ; Actually return length in eax, pointer is strbuf
    mov  rax, rcx
    pop  r13
    pop  r12
    pop  rbp
    ret

; ============================================================
; double_to_str3 — format double to "N.NNN" (3 decimal places)
; Input:  xmm0 = value
; Output: string in [strbuf], eax = length
; Clobbers: several registers
; ============================================================
double_to_str3:
    push rbp
    push r12
    push r13
    push r14
    push r15

    ; int_part = (uint64_t)xmm0
    cvtt2si r12, xmm0

    ; frac = xmm0 - int_part
    cvtsi2sd xmm1, r12
    subsd  xmm0, xmm1

    ; frac_int = (uint64_t)(frac * 1000)
    movsd  xmm1, [dq_1000]
    mulsd  xmm0, xmm1
    cvtt2si r13, xmm0     ; fractional digits as integer 0..999

    ; Write int_part
    mov  rsi, r12
    call ull_to_str
    mov  r14, rax          ; len of int part

    ; Write '.'
    lea  r15, [strbuf]
    add  r15, r14
    mov  byte [r15], '.'

    ; Write 3 fractional digits (zero-padded)
    ; r13 = 0..999
    add  r15, 1
    mov  rax, r13
    xor  rdx, rdx
    mov  r8, 100
    div  r8
    ; rax = hundreds (0-9), rdx = remainder (0-99)
    add  al, '0'
    mov  [r15], al
    add  r15, 1

    mov  rax, rdx
    xor  rdx, rdx
    mov  r8, 10
    div  r8
    add  al, '0'
    mov  [r15], al
    add  r15, 1

    mov  rax, rdx
    add  al, '0'
    mov  [r15], al

    ; total length = r14 + 4
    lea  rax, [r14 + 4]

    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    ret

; ============================================================
; double_to_str2 — format double to "N.NN" (2 decimal places)
; Input:  xmm0 = value (in xmm1 from caller? No, let's take xmm0)
;         Actually the caller puts rate in xmm1, let's use that.
;         I'll grab from xmm1.
; Output: string in [strbuf], eax = length
; ============================================================
double_to_str2:
    push rbp
    push r12
    push r13
    push r14
    push r15

    movsd  xmm0, [rsp+16]  ; reload from stack? No, let's just use xmm1
    ; Actually caller has rate in xmm1. Let's use xmm1:
    movapd xmm0, xmm1

    cvtt2si r12, xmm0

    cvtsi2sd xmm1, r12
    subsd  xmm0, xmm1

    movsd  xmm1, [dq_100]
    mulsd  xmm0, xmm1
    cvtt2si r13, xmm0     ; 0..99

    mov  rsi, r12
    call ull_to_str
    mov  r14, rax

    lea  r15, [strbuf]
    add  r15, r14
    mov  byte [r15], '.'
    add  r15, 1

    ; tens digit
    mov  rax, r13
    xor  rdx, rdx
    mov  r8, 10
    div  r8
    add  al, '0'
    mov  [r15], al
    add  r15, 1

    ; ones digit
    mov  rax, rdx
    add  al, '0'
    mov  [r15], al

    lea  rax, [r14 + 3]

    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    ret

section .data
nl_byte: db 10

section .note
; ============================================================
; Notes:
; 1. The `get_errno` helper uses the glibc TLS convention
;    (fs:[0x28] → TCB, errno at TCB+8). If linking against
;    a newer glibc that uses r14, the fallback `mov eax, r14;
;    add rax, 8; mov eax, [rax]` is included.
;
; 2. For a fully static binary with no glibc, replace
;    get_errno with a manual errno slot in BSS.
;
; 3. The sigaction handler address must be position-independent.
;    If linked at a non-PIE address the `lea rax, [handle_signal]`
;    in _start resolves correctly.
;
; 4. To build:
;      nasm -f elf64 piper.asm -o piper.o
;      ld -o piper piper.o -lc       (if using glibc errno)
;    Or fully static:
;      ld -o piper piper.o -nostdlib (and fix errno)
;
; 5. Performance: the byte-by-byte newline scan mirrors the
;    original C loop. For higher throughput you could use
;    SIMD (SSE/AVX) to scan for 0x0A bytes in chunks.
; ============================================================
