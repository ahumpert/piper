# piper — OpenCode Agent Instructions

## Build & run

```sh
make            # compile  `cc -O2 -Wall -Wextra -std=c11 -o piper piper.c`
make CC=gcc     # override compiler
make clean      # remove binary
sudo make install   # install to $(PREFIX)/bin/piper (default /usr/local)
```

## Architecture

Single-file C project (`piper.c`). Entry point is `main()`. No headers, no libraries beyond POSIX libc.

- Reads stdin in 64 KiB chunks, writes to stdout without buffering delay
- Stats go to stderr **only** — never stdout
- Handles SIGINT/SIGTERM for stats output; ignores SIGPIPE so EPIPE doesn't kill before stats printed
- On SIGPIPE/EPIPE (downstream closes early), prints stats and exits cleanly

## Working on piper.c

- C11, no extensions beyond POSIX. Use `cc -O2 -Wall -Wextra` as the standard flags — fix all warnings first.
- Do not add dependencies; this is a standalone tool.
