# Makefile for envv.

VERSION=1.7

SRCS=envv.c
FILES=$(SRCS) Makefile README envv.1 test.sh

#Which compiler to use?
CC=gcc

all: envv

envv: envv.c
	$(CC) -o envv $(CFLAGS) $(CDEFS) $(CEXTRAS) envv.c

# char is signed on some platforms and unsigned on others, so the tests run
# against the normal build and against one with unsigned char forced.
test: envv envv-uchar
	@status=0; for e in envv envv-uchar; do \
	   sh test.sh ./$$e || status=1; \
	done; exit $$status

envv-uchar: envv.c
	$(CC) -o envv-uchar $(CFLAGS) $(CDEFS) $(CEXTRAS) -funsigned-char envv.c

# The same tests with memory and undefined-behaviour checking
test-asan: envv-asan
	sh test.sh ./envv-asan

envv-asan: envv.c
	$(CC) -o envv-asan $(CFLAGS) $(CDEFS) $(CEXTRAS) -g -fsanitize=address,undefined -fno-sanitize-recover=undefined envv.c

.PHONY: all test test-asan clean clobber targz

clean:
	rm -f *~ *.o core

clobber:
	rm -f *~ *.o core envv envv-uchar envv-asan
	rm -rf *.dSYM

targz:
	git archive --format=tar --prefix=envv-$(VERSION)/ HEAD | gzip -v -9 > envv-$(VERSION).tar.gz
