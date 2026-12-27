/* CoreMark port: seeds, clock, start and end. See core_portme.h. */
#include "coremark.h"

uint32_t cycles(void);

#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

ee_u32 default_num_contexts = 1;

static CORE_TICKS start_val, stop_val;

void start_time(void) { start_val = cycles(); }
void stop_time(void) { stop_val = cycles(); }
CORE_TICKS get_time(void) { return stop_val - start_val; }
secs_ret time_in_secs(CORE_TICKS ticks) { return (secs_ret)ticks / (secs_ret)TICKS_PER_SECOND; }

void portable_init(core_portable *p, int *argc, char *argv[])
{
  (void)argc;
  (void)argv;
  p->portable_id = 1;
#ifdef START_MESSAGE
  ee_printf(START_MESSAGE);
#endif
}

void portable_fini(core_portable *p) { p->portable_id = 0; }
