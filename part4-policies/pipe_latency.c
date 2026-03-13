/*
 * LKP Project 2 - Part 4: Pipe Latency Measurement
 *
 * pipe_latency.c - Measures round-trip pipe latency between two processes
 *
 * Creates two processes connected by a pair of pipes. They ping-pong
 * a byte back and forth, measuring the round-trip time in microseconds.
 *
 * Usage: ./pipe_latency [iterations]
 * Default: 10000 iterations
 *
 * Output: CSV to stdout (iteration, latency_us)
 * Summary: printed to stderr
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <sys/wait.h>
#include <math.h>

#define DEFAULT_ITERATIONS 10000
#define WARMUP_ITERATIONS  100

static inline long long timespec_to_ns(struct timespec *ts)
{
    return (long long)ts->tv_sec * 1000000000LL + ts->tv_nsec;
}

static int compare_double(const void *a, const void *b)
{
    double da = *(const double *)a;
    double db = *(const double *)b;
    if (da < db) return -1;
    if (da > db) return 1;
    return 0;
}

int main(int argc, char *argv[])
{
    int iterations = DEFAULT_ITERATIONS;
    int pipe_parent_to_child[2]; /* parent writes, child reads */
    int pipe_child_to_parent[2]; /* child writes, parent reads */
    pid_t pid;
    char byte = 'x';

    if (argc > 1)
        iterations = atoi(argv[1]);
    if (iterations <= 0)
        iterations = DEFAULT_ITERATIONS;

    if (pipe(pipe_parent_to_child) < 0 || pipe(pipe_child_to_parent) < 0) {
        perror("pipe");
        return 1;
    }

    pid = fork();
    if (pid < 0) {
        perror("fork");
        return 1;
    }

    if (pid == 0) {
        /* Child: read from parent, write back */
        close(pipe_parent_to_child[1]); /* close write end */
        close(pipe_child_to_parent[0]); /* close read end */

        for (int i = 0; i < WARMUP_ITERATIONS + iterations; i++) {
            if (read(pipe_parent_to_child[0], &byte, 1) != 1)
                break;
            if (write(pipe_child_to_parent[1], &byte, 1) != 1)
                break;
        }

        close(pipe_parent_to_child[0]);
        close(pipe_child_to_parent[1]);
        _exit(0);
    }

    /* Parent: write to child, measure round-trip time */
    close(pipe_parent_to_child[0]); /* close read end */
    close(pipe_child_to_parent[1]); /* close write end */

    double *latencies = malloc(sizeof(double) * iterations);
    if (!latencies) {
        perror("malloc");
        return 1;
    }

    /* Warmup */
    for (int i = 0; i < WARMUP_ITERATIONS; i++) {
        if (write(pipe_parent_to_child[1], &byte, 1) != 1) break;
        if (read(pipe_child_to_parent[0], &byte, 1) != 1) break;
    }

    /* Measurement */
    fprintf(stdout, "iteration,latency_us\n");

    for (int i = 0; i < iterations; i++) {
        struct timespec start, end;

        clock_gettime(CLOCK_MONOTONIC, &start);
        if (write(pipe_parent_to_child[1], &byte, 1) != 1) break;
        if (read(pipe_child_to_parent[0], &byte, 1) != 1) break;
        clock_gettime(CLOCK_MONOTONIC, &end);

        long long elapsed_ns = timespec_to_ns(&end) - timespec_to_ns(&start);
        latencies[i] = (double)elapsed_ns / 1000.0; /* convert to us */

        fprintf(stdout, "%d,%.3f\n", i, latencies[i]);
    }

    close(pipe_parent_to_child[1]);
    close(pipe_child_to_parent[0]);
    waitpid(pid, NULL, 0);

    /* Compute statistics */
    qsort(latencies, iterations, sizeof(double), compare_double);

    double sum = 0.0;
    for (int i = 0; i < iterations; i++)
        sum += latencies[i];
    double avg = sum / iterations;

    double variance = 0.0;
    for (int i = 0; i < iterations; i++)
        variance += (latencies[i] - avg) * (latencies[i] - avg);
    variance /= iterations;
    double stddev = sqrt(variance);

    double p50 = latencies[iterations / 2];
    double p99 = latencies[(int)(iterations * 0.99)];
    double p999 = latencies[(int)(iterations * 0.999)];
    double min_lat = latencies[0];
    double max_lat = latencies[iterations - 1];

    fprintf(stderr, "\n=== Pipe Latency Results ===\n");
    fprintf(stderr, "Iterations: %d\n", iterations);
    fprintf(stderr, "Avg:    %.3f us\n", avg);
    fprintf(stderr, "Stddev: %.3f us\n", stddev);
    fprintf(stderr, "Min:    %.3f us\n", min_lat);
    fprintf(stderr, "P50:    %.3f us\n", p50);
    fprintf(stderr, "P99:    %.3f us\n", p99);
    fprintf(stderr, "P99.9:  %.3f us\n", p999);
    fprintf(stderr, "Max:    %.3f us\n", max_lat);

    free(latencies);
    return 0;
}
