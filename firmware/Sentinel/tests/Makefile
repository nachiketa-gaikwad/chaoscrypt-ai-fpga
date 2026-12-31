# Makefile for PC-side known-answer tests
# Run from: Sentinel/tests/
#
# Usage:
#   make        — build and run all tests
#   make clean  — remove build artifacts

CC      = gcc
CFLAGS  = -O2 -Wall -Wextra -std=c11

TARGETS = test_ck ck_extended_test

.PHONY: all clean run

all: $(TARGETS)
	./test_ck
	./ck_extended_test

test_ck: test_chaotic_keystream.c fpga_responder.h chaotic_keystream.h
	$(CC) $(CFLAGS) -o test_ck test_chaotic_keystream.c

ck_extended_test: ck_extended_test.c fpga_responder.h chaotic_keystream.h
	$(CC) $(CFLAGS) -o ck_extended_test ck_extended_test.c

run: all

clean:
	rm -f $(TARGETS) *.exe
