# LKP Project 2 - Part 4: Pipe Latency Tool
CC = gcc
CFLAGS = -O2 -Wall -Wextra
LDFLAGS = -lm

all: pipe_latency

pipe_latency: pipe_latency.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -f pipe_latency

test: pipe_latency
	./pipe_latency 1000 > /dev/null

.PHONY: all clean test
