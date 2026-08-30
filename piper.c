/*
 * piper - transparent stdin->stdout passthrough that reports throughput
 * stats on termination.
 *
 * Usage:  ls -la | piper | less
 *
 * Data is copied to stdout as soon as it is read (no buffering delay),
 * so it works as a drop-in stage in any pipeline. Stats (bytes, lines,
 * elapsed time, throughput) are written to stderr - never to stdout -
 * so they never corrupt the piped data. Stats are printed both on a
 * normal EOF and on SIGINT/SIGTERM (e.g. Ctrl+C), and also when the
 * downstream reader closes its end early (SIGPIPE/EPIPE).
 */

#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_terminate = 0;
static unsigned long long g_bytes = 0;
static unsigned long long g_lines = 0;
static struct timespec g_start;

static void handle_signal(int sig) {
    (void)sig;
    g_terminate = 1;
}

static double elapsed_seconds(void) {
    struct timespec end;
    clock_gettime(CLOCK_MONOTONIC, &end);
    return (end.tv_sec - g_start.tv_sec) + (end.tv_nsec - g_start.tv_nsec) / 1e9;
}

static void print_stats(void) {
    double elapsed = elapsed_seconds();
    double rate = elapsed > 0 ? (double)g_bytes / elapsed : 0.0;

    fprintf(stderr,
        "\n--- piper stats ---\n"
        "bytes:      %llu\n"
        "lines:      %llu\n"
        "time:       %.3f s\n"
        "throughput: %.2f B/s\n",
        g_bytes, g_lines, elapsed, rate);
}

int main(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    /* Handle a closed downstream pipe via EPIPE from write(), not a
     * default-action SIGPIPE that would kill us before stats print. */
    signal(SIGPIPE, SIG_IGN);

    clock_gettime(CLOCK_MONOTONIC, &g_start);

    char buf[65536];
    while (!g_terminate) {
        ssize_t n = read(STDIN_FILENO, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR)
                continue;
            perror("piper: read");
            break;
        }
        if (n == 0) /* EOF */
            break;

        ssize_t written = 0;
        while (written < n) {
            ssize_t w = write(STDOUT_FILENO, buf + written, n - written);
            if (w < 0) {
                if (errno == EINTR)
                    continue;
                if (errno == EPIPE) {
                    g_terminate = 1;
                    break;
                }
                perror("piper: write");
                g_terminate = 1;
                break;
            }
            written += w;
        }

        ssize_t counted = written;
        g_bytes += (unsigned long long)counted;
        for (ssize_t i = 0; i < counted; i++) {
            if (buf[i] == '\n')
                g_lines++;
        }
    }

    print_stats();
    return 0;
}
