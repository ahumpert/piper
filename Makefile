CC      ?= cc
CFLAGS  ?= -O2 -Wall -Wextra -std=c11
PREFIX  ?= /usr/local

.PHONY: all clean install uninstall

all: piper

piper: piper.c
	$(CC) $(CFLAGS) -o $@ $<

clean:
	rm -f piper

install: piper
	install -m 0755 piper $(PREFIX)/bin/piper

uninstall:
	rm -f $(PREFIX)/bin/piper
