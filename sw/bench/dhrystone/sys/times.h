/* Stands in for the C library's header, whose prototype of times() contradicts the declaration
   in dhry_1.c. The time is mcycle, and the build sets HZ to 1,000,000: a nominal 1 MHz clock. */
#ifndef BENCH_SYS_TIMES_H
#define BENCH_SYS_TIMES_H
struct tms { long tms_utime, tms_stime, tms_cutime, tms_cstime; };
#endif
