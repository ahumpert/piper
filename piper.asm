; ============================================================
; piper.asm — x86-64 Linux, pure syscalls (no libc, no glibc)
; Build:   nasm -f elf64 piper.asm -o piper.o
;          ld -o piper piper.o -nostdlib
; Usage:   cat bigfile | ./piper
; ============================================================

BITS 64

%define SYS_read           0
%define SYS_write          1
%define SYS_sigaction     13
%define SYS_clock_gettime 228
%define SYS_signal         48
%define SYS_rt_sigreturn   15
%define SYS_exit           60

%define STDIN_FILENO       0
%define STDOUT_FILENO      1
%define STDERR_FILENO      2
%define CLOCK_MONOTONIC    1
%define SIGINT             2
%define SIGTERM           15
%define SIGPIPE           13
%define SIG_IGN            1
%define SA_RESTORER        0x04000000
%define EINTR              4
%define EPIPE             32

section .bss
    align 8
    g_terminate:   resd  1
    g_bytes:       resq  1
    g_lines:       resq  1
    g_start_sec:   resq  1
    g_start_nsec:  resq  1
    buf:           resb  65536
    strbuf:        resb  64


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

    nl_byte:       db 10

align 16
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
    ; Set the termination flag; then `ret` into the restorer stub which
    ; invokes rt_sigreturn. On x86-64 the restorer is entered with rsp
    ; pointing at the ucontext, as the kernel expects.
    mov  dword [g_terminate], 1
    ret

; Minimal restorer stub (required by SA_RESTORER); rt_sigreturn
; restores the context and does not come back here in normal flow.
; x86-64 signal restorer: when (SA_RESTORER is set) the kernel returns
; here after the handler, we invoke rt_sigreturn to restore context.
sa_restorer_stub:
    mov  eax, SYS_rt_sigreturn
    syscall

; ============================================================
; _start
; ============================================================
_start:
    push rbp
    mov  rbp, rsp


    ; ---- init globals ----
    mov  dword [g_terminate], 0
    mov  qword [g_bytes],     0
    mov  qword [g_lines],     0

    ; ---- sigaction struct on stack ----
    ; struct sigaction { void(*handler)(int); unsigned long flags;
    ;                    void(*restorer)(void); sigset_t mask; }
    ; Note: x86-64 rt_sigaction requires SA_RESTORER + a restorer stub
    ; (rt_sigreturn), and there is no raw `signal` syscall on x86-64.
    sub  rsp, 32
    lea  rax, [sa_restorer_stub]
    mov  qword [rbp-16], rax   ; sa_restorer
    mov  qword [rbp-24], SA_RESTORER  ; sa_flags
    xor  qword [rbp-8],  0     ; sa_mask (empty)

    ; sigaction(SIGPIPE, SIG_IGN)
    mov  qword [rbp-32], SIG_IGN
    mov  edi, SIGPIPE
    lea  rsi, [rbp-32]
    xor  edx, edx
    mov  r10, 8             ; sigsetsize = sizeof(kernel sigset_t)
    mov  eax, SYS_sigaction
    syscall

    ; sigaction(SIGINT, &sa, NULL)  -> handle_signal
    lea  rax, [handle_signal]
    mov  qword [rbp-32], rax
    mov  edi, SIGINT
    lea  rsi, [rbp-32]
    xor  edx, edx
    mov  r10, 8
    mov  eax, SYS_sigaction
    syscall

    ; sigaction(SIGTERM, &sa, NULL) -> handle_signal
    mov  edi, SIGTERM
    lea  rsi, [rbp-32]
    xor  edx, edx
    mov  r10, 8
    mov  eax, SYS_sigaction
    syscall

    add  rsp, 32

    ; ---- clock_gettime(CLOCK_MONOTONIC, &g_start) ----
    mov  edi, CLOCK_MONOTONIC
    lea  rsi, [g_start_sec]
    mov  eax, SYS_clock_gettime
    syscall

    ; =================== main loop ===================
.loop:
    cmp  dword [g_terminate], 0
    jne  .done

    ; ---- read(STDIN_FILENO, buf, 65536) ----
    mov  edi, STDIN_FILENO
    lea  rsi, [buf]
    mov  edx, 65536
    mov  eax, SYS_read
    syscall

    ; On error, rax is negative: -EINTR = -4, -EAGAIN = -11, etc.
    test rax, rax
    js   .read_err          ; rax < 0 → error
    jz   .done              ; rax == 0 → EOF

    ; NOTE: the `syscall` instruction clobbers rcx (and r11).
    ; Use r9 for the byte count so it survives across the write syscall.
    mov  r9, rax            ; n = bytes read

    ; ---- write loop ----
    xor  r8, r8            ; written = 0

.write_loop:
    cmp  r8, r9
    jge  .after_write

    lea  rsi, [buf]
    add  rsi, r8
    mov  rdi, STDOUT_FILENO
    mov  rdx, r9
    sub  rdx, r8
    mov  eax, SYS_write
    syscall

    test rax, rax
    js   .write_err         ; rax < 0 → error

    add  r8, rax            ; written += w
    jmp  .write_loop

.write_err:
    ; rax is negative; negate to get errno value
    neg  eax
    cmp  eax, EINTR
    je   .write_loop        ; retry on EINTR
    cmp  eax, EPIPE
    je   .epipe
    ; other write error
    mov  rdi, STDERR_FILENO
    lea  rsi, [err_write]
    mov  rdx, err_write.len_err_write
    mov  eax, SYS_write
    syscall
    mov  dword [g_terminate], 1
    jmp  .done

.epipe:
    mov  dword [g_terminate], 1
    jmp  .done

.read_err:
    ; rax is negative; negate to get errno value
    neg  eax
    cmp  eax, EINTR
    je   .loop              ; retry on EINTR
    mov  rdi, STDERR_FILENO
    lea  rsi, [err_read]
    mov  rdx, err_read.len_err_read
    mov  eax, SYS_write
    syscall
    jmp  .done

.after_write:
    ; ---- count bytes ----
    add  qword [g_bytes], r8

    ; ---- count newlines ----
    lea  rax, [buf]
    xor  rcx, rcx            ; i = 0
.count_nl:
    cmp  rcx, r8
    jge  .count_done
    cmp  byte [rax+rcx], 10
    jne  .not_nl
    inc  qword [g_lines]
.not_nl:
    inc  rcx
    jmp  .count_nl
.count_done:
    jmp  .loop

.done:
    ; ---- print stats, then exit ----
    call print_stats
    xor  edi, edi
    mov  eax, SYS_exit
    syscall

; ============================================================
; print_stats — format and write stats to stderr
; ============================================================
print_stats:
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub  rsp, 16

    ; ---- get end time ----
    mov  edi, CLOCK_MONOTONIC
    lea  rsi, [rsp]
    mov  eax, SYS_clock_gettime
    syscall

    mov  r12, [rsp]         ; end.tv_sec
    mov  r13, [rsp+8]       ; end.tv_nsec

    ; ---- subtract start ----
    sub  r12, [g_start_sec]
    sub  r13, [g_start_nsec]
    cmp  r13, 0
    jge  .noborrow
    add  r13, 1000000000
    sub  r12, 1
.noborrow:

    ; ---- elapsed = r12 + r13 / 1e9 ----
    cvtsi2sd xmm0, r12
    cvtsi2sd xmm1, r13
    movsd   xmm2, [dq_1e9]
    divsd   xmm1, xmm2
    addsd   xmm0, xmm1
    movsd   [rsp], xmm0     ; store elapsed for later

    ; ---- header ----
    mov  rdi, STDERR_FILENO
    lea  rsi, [stats_hdr]
    mov  rdx, stats_hdr.len_hdr
    mov  eax, SYS_write
    syscall

    ; ---- bytes ----
    mov  rdi, STDERR_FILENO
    lea  rsi, [lbl_bytes]
    mov  rdx, lbl_bytes.len_bytes
    mov  eax, SYS_write
    syscall

    mov  rsi, [g_bytes]
    call ull_to_str
    mov  rdi, STDERR_FILENO
    lea  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    mov  rdi, STDERR_FILENO
    lea  rsi, [nl_byte]
    mov  rdx, 1
    mov  eax, SYS_write
    syscall

    ; ---- lines ----
    mov  rdi, STDERR_FILENO
    lea  rsi, [lbl_lines]
    mov  rdx, lbl_lines.len_lines
    mov  eax, SYS_write
    syscall

    mov  rsi, [g_lines]
    call ull_to_str
    mov  rdi, STDERR_FILENO
    lea  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    mov  rdi, STDERR_FILENO
    lea  rsi, [nl_byte]
    mov  rdx, 1
    mov  eax, SYS_write
    syscall

    ; ---- time ----
    mov  rdi, STDERR_FILENO
    lea  rsi, [lbl_time]
    mov  rdx, lbl_time.len_time
    mov  eax, SYS_write
    syscall

    movsd xmm0, [rsp]       ; elapsed
    call  double_to_str3
    mov  rdi, STDERR_FILENO
    lea  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    mov  rdi, STDERR_FILENO
    lea  rsi, [suf_sec]
    mov  rdx, suf_sec.len_suf_sec
    mov  eax, SYS_write
    syscall

    ; ---- throughput ----
    mov  rdi, STDERR_FILENO
    lea  rsi, [lbl_tp]
    mov  rdx, lbl_tp.len_tp
    mov  eax, SYS_write
    syscall

    ; rate = g_bytes / elapsed
    mov  rsi, [g_bytes]
    cvtsi2sd xmm1, rsi
    movsd   xmm0, [rsp]      ; elapsed
    pxor    xmm2, xmm2
    ucomisd xmm0, xmm2
    jbe  .zero_rate
    divsd   xmm1, xmm0
.zero_rate:
    movapd  xmm0, xmm1
    call    double_to_str2
    mov  rdi, STDERR_FILENO
    lea  rsi, [strbuf]
    mov  rdx, rax
    mov  eax, SYS_write
    syscall

    mov  rdi, STDERR_FILENO
    lea  rsi, [suf_bs]
    mov  rdx, suf_bs.len_suf_bs
    mov  eax, SYS_write
    syscall

    add  rsp, 16
    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    ret

; ============================================================
; ull_to_str — convert 64-bit unsigned int to decimal string
; Input:  rsi = value
; Output: string in [strbuf], eax = length
; Clobbers: rax, rbx, rcx, rdx, rdi, rsi
; ============================================================
ull_to_str:
    push rbp
    push rbx
    push rcx
    push rdx

    mov  rax, rsi           ; value
    lea  rdi, [strbuf+63]
    mov  byte [rdi], 0
    xor  rcx, rcx           ; digit count

    test rax, rax
    jnz  .digits

    dec  rdi
    mov  byte [rdi], '0'
    inc  rcx
    jmp  .copy

.digits:
    xor  rdx, rdx
    mov  rbx, 10
    div  rbx
    add  dl, '0'
    dec  rdi
    mov  [rdi], dl
    inc  rcx
    test rax, rax
    jnz  .digits

.copy:
    mov  rax, rcx           ; return length
    mov  rsi, rdi           ; source
    lea  rdi, [strbuf]      ; dest
    rep  movsb

    pop  rdx
    pop  rcx
    pop  rbx
    pop  rbp
    ret

; ============================================================
; double_to_str3 — format double to "N.NNN" (3 decimal places)
; Input:  xmm0 = value (>= 0)
; Output: string in [strbuf], eax = length
; ============================================================
double_to_str3:
    push rbp
    push r12
    push r13
    push r14
    push r15

    cvttsd2si r12, xmm0     ; int part
    cvtsi2sd xmm1, r12
    subsd   xmm0, xmm1
    movsd   xmm1, [dq_1000]
    mulsd   xmm0, xmm1
    cvttsd2si r13, xmm0     ; 0..999

    mov  rsi, r12
    call ull_to_str
    mov  r14, rax

    lea  r15, [strbuf]
    add  r15, r14
    mov  byte [r15], '.'
    inc  r15

    mov  rax, r13
    xor  rdx, rdx
    mov  r8, 100
    div  r8
    add  al, '0'
    mov  [r15], al
    inc  r15

    mov  rax, rdx
    xor  rdx, rdx
    mov  r8, 10
    div  r8
    add  al, '0'
    mov  [r15], al
    inc  r15

    mov  rax, rdx
    add  al, '0'
    mov  [r15], al

    mov  rax, r14
    add  rax, 4

    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    ret

; ============================================================
; double_to_str2 — format double to "N.NN" (2 decimal places)
; Input:  xmm0 = value (>= 0)
; Output: string in [strbuf], eax = length
; ============================================================
double_to_str2:
    push rbp
    push r12
    push r13
    push r14
    push r15

    cvttsd2si r12, xmm0     ; int part
    cvtsi2sd xmm1, r12
    subsd   xmm0, xmm1
    movsd   xmm1, [dq_100]
    mulsd   xmm0, xmm1
    cvttsd2si r13, xmm0     ; 0..99

    mov  rsi, r12
    call ull_to_str
    mov  r14, rax

    lea  r15, [strbuf]
    add  r15, r14
    mov  byte [r15], '.'
    inc  r15

    mov  rax, r13
    xor  rdx, rdx
    mov  r8, 10
    div  r8
    add  al, '0'
    mov  [r15], al
    inc  r15

    mov  rax, rdx
    add  al, '0'
    mov  [r15], al

    mov  rax, r14
    add  rax, 3

    pop  r15
    pop  r14
    pop  r13
    pop  r12
    pop  rbp
    ret
