// piper.rs - transparent stdin->stdout passthrough that reports throughput
// stats on termination.
//
// Port of piper.c / piper.asm to Rust. No external crates; raw x86-64
// Linux syscalls via inline asm so EINTR/EPIPE are handled exactly like
// the C/asm versions. Target: x86_64-unknown-linux-*.
//
// Usage:  ls -la | ./piper_rust | less
//
// Data is copied to stdout as soon as it is read (no buffering delay),
// so it works as a drop-in stage in any pipeline. Stats (bytes, lines,
// elapsed time, throughput) are written to stderr - never to stdout -
// so they never corrupt the piped data. Stats are printed both on a
// normal EOF and on SIGINT/SIGTERM (e.g. Ctrl+C), and also when the
// downstream reader closes its end early (EPIPE).

#![allow(clippy::cast_possible_wrap)]

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

const BUF_SIZE: usize = 65536;
const STDIN_FILENO: i32 = 0;
const STDOUT_FILENO: i32 = 1;
const EINTR: i64 = 4;
const EPIPE: i64 = 32;
const SYS_READ: u64 = 0;
const SYS_WRITE: u64 = 1;

// --- Linux x86-64 signal plumbing (matches piper.asm) ---
const SYS_SIGACTION: u64 = 13;
const SYS_RT_SIGRETURN: u64 = 15;
const SIGINT: i32 = 2;
const SIGTERM: i32 = 15;
const SIGPIPE: i32 = 13;
const SIG_IGN: usize = 1; // (void *)1
const SA_RESTORER: usize = 0x04000000;
const SIGSET_SIZE: u64 = 8; // sizeof(kernel_sigset_t) on x86-64

static TERMINATE: AtomicBool = AtomicBool::new(false);

/// Signal handler - sets the termination flag.
extern "C" fn handle_signal(_sig: i32) {
    TERMINATE.store(true, Ordering::Relaxed);
}

/// `rt_sigreturn` restorer stub required by SA_RESTORER on x86-64.
extern "C" fn sa_restorer_stub() {
    unsafe {
        core::arch::asm!("syscall", inlateout("rax") SYS_RT_SIGRETURN as i64 => _, options(nostack));
    }
}

/// Layout of kernel `struct sigaction` on x86-64.
#[repr(C)]
struct KernelSigaction {
    handler: usize,
    flags: usize,
    restorer: usize,
    mask: u64,
}

#[inline]
unsafe fn install_signal(sig: i32, handler: usize) -> i64 {
    let ka = KernelSigaction {
        handler,
        flags: SA_RESTORER,
        restorer: sa_restorer_stub as *const () as usize,
        mask: 0,
    };
    sys_call(SYS_SIGACTION, sig as u64, &ka as *const KernelSigaction as u64, 0, SIGSET_SIZE)
}

#[inline]
unsafe fn sys_call(num: u64, a1: u64, a2: u64, a3: u64, a4: u64) -> i64 {
    let ret: i64;
    core::arch::asm!(
        "syscall",
        inlateout("rax") num as i64 => ret,
        in("rdi") a1 as i64,
        in("rsi") a2 as i64,
        in("rdx") a3 as i64,
        in("r10") a4 as i64,
        lateout("rcx") _,
        lateout("r11") _,
        lateout("rdi") _,
        lateout("rsi") _,
        lateout("rdx") _,
        lateout("r10") _,
        options(nostack),
    );
    ret
}

fn elapsed_seconds(start: Instant) -> f64 {
    Instant::now().duration_since(start).as_secs_f64()
}

fn print_stats(bytes: u64, lines: u64, start: Instant) {
    let elapsed = elapsed_seconds(start);
    let rate = if elapsed > 0.0 { bytes as f64 / elapsed } else { 0.0 };
    eprint!(
        "\n--- piper stats ---\n\
         bytes:      {bytes}\n\
         lines:      {lines}\n\
         time:       {elapsed:.3} s\n\
         throughput: {rate:.2} B/s\n"
    );
}

fn main() {
    unsafe {
        let r = install_signal(SIGINT, handle_signal as *const () as usize);
        assert!(r >= 0, "install SIGINT handler failed: errno {}", -r);
        let r = install_signal(SIGTERM, handle_signal as *const () as usize);
        assert!(r >= 0, "install SIGTERM handler failed: errno {}", -r);
        // Handle a closed downstream pipe via EPIPE from write(), not a
        // default-action SIGPIPE that would kill us before stats print.
        let r = install_signal(SIGPIPE, SIG_IGN);
        assert!(r >= 0, "ignore SIGPIPE failed: errno {}", -r);
    }

    let start = Instant::now();
    let mut buf = [0u8; BUF_SIZE];
    let mut bytes: u64 = 0;
    let mut lines: u64 = 0;

    loop {
        if TERMINATE.load(Ordering::Relaxed) {
            break;
        }

        // ---- read(STDIN_FILENO, buf, BUF_SIZE) ----
        let n = unsafe {
            sys_call(
                SYS_READ,
                STDIN_FILENO as u64,
                buf.as_mut_ptr() as u64,
                BUF_SIZE as u64,
                0,
            )
        };
        if n < 0 {
            if -n == EINTR {
                continue;
            }
            eprintln!("piper: read: error (errno {})", -n);
            break;
        }
        if n == 0 {
            break; // EOF
        }
        let n = n as usize;

        // ---- write loop ----
        let mut written: usize = 0;
        let mut aborted = false;
        while written < n {
            let w = unsafe {
                sys_call(
                    SYS_WRITE,
                    STDOUT_FILENO as u64,
                    buf[written..].as_ptr() as u64,
                    (n - written) as u64,
                    0,
                )
            };
            if w < 0 {
                let e = -w;
                if e == EINTR {
                    continue;
                }
                if e == EPIPE {
                    aborted = true;
                    break;
                }
                eprintln!("piper: write: error (errno {})", e);
                aborted = true;
                break;
            }
            written += w as usize;
        }
        if aborted {
            break;
        }

        bytes += written as u64;
        lines += buf[..written].iter().filter(|&&b| b == b'\n').count() as u64;
    }

    print_stats(bytes, lines, start);
}
