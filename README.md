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
