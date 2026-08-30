# piper

Transparent stdin→stdout passthrough that reports throughput stats on termination.

## Usage

```sh
ls -la | ./piper | less
```

Data reaches stdout with no buffering delay — a drop-in pipeline stage. Stats (bytes, lines, elapsed time, throughput) go to stderr so they never corrupt piped data. Printed on EOF and SIGINT/SIGTERM.

## Build

```sh
make          # default: cc, -O2 -Wall -Wextra -std=c11
make CC=gcc   # override compiler
sudo make install        # install to /usr/local/bin/piper (override with PREFIX)
sudo make uninstall
```

Binary is a single translation unit compiled by `make`. No dependencies.
insgesamt 132
drwxr-xr-x 1 arndt staff   220 30. Aug 19:58 .
drwxr-xr-x 1 arndt staff   760 30. Aug 13:38 ..
-rw-r--r-- 1 arndt staff   897 29. Aug 14:07 AGENTS.md
-rwxr-xr-x 1 arndt staff 34120 29. Aug 14:07 cpiper
drwxr-xr-x 1 arndt staff   220 30. Aug 19:58 .git
-rw-r--r-- 1 arndt staff   122 29. Aug 14:07 .gitignore
-rw-r--r-- 1 arndt staff   284 29. Aug 14:07 Makefile
-rwxr-xr-x 1 arndt staff 16584 30. Aug 19:58 piper     
-rw-r--r-- 1 arndt staff 12446 29. Aug 15:46 piper.asm
-rwxr-xr-x 1 arndt staff 10840 30. Aug 19:58 piper_asm
-rw-r--r-- 1 arndt staff    69 30. Aug 11:46 piper_asm.sh
-rw-r--r-- 1 arndt staff  2919 30. Aug 11:52 piper.c
-rw-r--r-- 1 arndt staff 15032 29. Aug 14:07 piper_glibc.asm
-rw-r--r-- 1 arndt staff  5152 30. Aug 19:58 piper.o
-rw-r--r-- 1 arndt staff   630 29. Aug 14:07 README.md
