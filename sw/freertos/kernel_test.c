/* Test of FreeRTOS on this core, by the program itself: context switches, both ways into the kernel (interrupt
   and ECALL), critical sections, the tick, and the services on top of them. A failed check prints its number.
   At the end the program measures what a switch and an interrupt cost. The same file runs in lockstep with Spike
   and on the FPGA system (docs/freertos.md). */
#include "FreeRTOS.h"
#include "task.h"
#include "queue.h"
#include "semphr.h"
#include "timers.h"
#include "platform.h"

#define TICK_CYCLES ((uint32_t)(configCPU_CLOCK_HZ / configTICK_RATE_HZ))
/* At least n ticks, and more of them when they are short. */
#define TICKS(n)    ((n) + 800000 / TICK_CYCLES)

/* The timer task of the kernel has the highest priority, configMAX_PRIORITIES - 1. */
enum { LOW = 1, MID, HIGH, CONTROL, ISR_TASK };

int reg_check_spin(uint32_t seed, volatile uint32_t *rounds);          /* helpers.S */
int reg_check_yield(uint32_t seed, volatile uint32_t *rounds);
void store_at(uint32_t time, volatile uint32_t *address, uint32_t value);

static uint32_t failed;

static void check(uint32_t number, int ok)
{
  if (ok) return;
  failed++;
  put_text("check ");
  put_number(number);
  put_text(" FAILED\n");
}

typedef struct { uint32_t least, most, n; } range_t;

static void note(range_t *r, uint32_t v)
{
  if (!r->n++) r->least = r->most = v;
  if (v < r->least) r->least = v;
  if (v > r->most) r->most = v;
}

static void show(const char *what, const range_t *r)
{
  put_text(what);
  put_number(r->least);
  put_text(" to ");
  put_number(r->most);
  put_text(" cycles\n");
}

static TaskHandle_t start(TaskFunction_t code, uint32_t arg, UBaseType_t priority)
{
  TaskHandle_t t = NULL;
  configASSERT(xTaskCreate(code, "test", configMINIMAL_STACK_SIZE, (void *)arg, priority, &t) == pdPASS);
  return t;
}

/* Waits until *v is at least n. How long that takes depends on the memory and on the length of a tick, so this gives
   up only when *v has not changed for 300 ticks. */
static int grows_to(volatile uint32_t *v, uint32_t n)
{
  uint32_t last = *v;
  for (int still = 0; still < 300 && *v < n; still++) {
    if (*v != last) still = 0;
    last = *v;
    vTaskDelay(1);
  }
  return *v >= n;
}

static int reaches(volatile uint32_t *v, uint32_t n) { return grows_to(v, n) && *v == n; }

/* --- Interrupts and exceptions --------------------------------------------------------------------------- */
static volatile uint32_t ticks_seen, soft_seen, soft_from_tick, exception_expected, exception_cause;
static volatile uint32_t woken, stamp, measuring;
static volatile uint32_t wrong_stack;
static TaskHandle_t isr_task;
static range_t interrupt_to_task;

/* The port gives interrupts a stack of their own. */
static void on_interrupt_stack(void)
{
  extern const StackType_t xISRStackTop;
  uint32_t here = (uint32_t)__builtin_frame_address(0);
  if (here > xISRStackTop || here < xISRStackTop - 4 * configISR_STACK_SIZE_WORDS) wrong_stack++;
}

void vApplicationTickHook(void)
{
  ticks_seen++;
  on_interrupt_stack();
  /* A second interrupt right behind the tick, in half of the ticks and without a pattern: the task that it wakes
     moves the round robin on by one, and in every tick that can keep a task from ever running. */
  if (soft_from_tick && ticks_seen * 0x9E3779B1u >> 31) MSIP = 1;
}

/* The port calls this for every interrupt but the timer's. Only the software interrupt is enabled. */
void freertos_risc_v_application_interrupt_handler(uint32_t cause)
{
  BaseType_t higher = pdFALSE;
  configASSERT(cause == 0x80000003u);
  MSIP = 0;
  soft_seen++;
  on_interrupt_stack();
  vTaskNotifyGiveFromISR(isr_task, &higher);
  portYIELD_FROM_ISR(higher);
}

/* And this for every exception but ECALL. It returns to the instruction behind the one that failed. */
void freertos_risc_v_application_exception_handler(uint32_t cause)
{
  if (!exception_expected) {
    put_text("unexpected exception ");
    put_number(cause);
    put_text(", FAILED\n");
    finish(1);
  }
  exception_expected = 0;
  exception_cause = cause;
}

static void isr_code(void *p)
{
  (void)p;
  for (;;) {
    ulTaskNotifyTake(pdFALSE, portMAX_DELAY);
    if (measuring) note(&interrupt_to_task, cycles() - stamp);
    woken++;
  }
}

/* --- Registers and critical sections under time slicing -------------------------------------------------- */
static volatile uint32_t rounds[3], differences, stop, ended;
static volatile uint32_t guarded, unguarded, counted[2];

static void spin_code(void *p)
{
  differences += (uint32_t)reg_check_spin(0x5A5A1234u ^ (uint32_t)p << 28, &rounds[(uint32_t)p]);
  vTaskSuspend(NULL);
}

static void yield_code(void *p)
{
  differences += (uint32_t)reg_check_yield(0xC3C35678u ^ (uint32_t)p << 28, &rounds[(uint32_t)p]);
  vTaskSuspend(NULL);
}

/* Two tasks count in the same two variables, in one of them without protection. That one has to lose counts,
   or the interrupts never came at a bad moment and the other one proves nothing. */
static void count_code(void *p)
{
  uint32_t n = 0;
  while (!stop) {
    uint32_t bad = unguarded;
    taskENTER_CRITICAL();
    uint32_t good = guarded;
    taskENTER_CRITICAL();                            /* nested */
    for (volatile int i = 0; i < 20; i++) { }
    taskEXIT_CRITICAL();
    guarded = good + 1;
    taskEXIT_CRITICAL();
    unguarded = bad + 1;
    n++;
  }
  counted[(uint32_t)p] = n;
  taskENTER_CRITICAL();
  ended++;
  taskEXIT_CRITICAL();
  vTaskDelete(NULL);
}

static void test_switching(void)
{
  TaskHandle_t t[3];
  uint32_t soft = soft_seen, up = woken;
  soft_from_tick = 1;
  start(count_code, 0, LOW);
  start(count_code, 1, LOW);
  t[0] = start(spin_code, 0, LOW);
  t[1] = start(spin_code, 1, LOW);
  t[2] = start(yield_code, 2, LOW);
  vTaskDelay(TICKS(60));
  int enough = grows_to(&guarded, 1000);
  enough &= grows_to(&rounds[0], 51) && grows_to(&rounds[1], 51) && grows_to(&rounds[2], 6);
  stop = 1;
  soft_from_tick = 0;
  check(1, reaches(&ended, 2) && guarded == counted[0] + counted[1]);
  check(2, unguarded < guarded && counted[0] > 100 && counted[1] > 100);
  check(3, differences == 0 && enough);
  check(4, soft_seen - soft >= 20 && soft_seen - soft == woken - up);
  for (int i = 0; i < 3; i++) vTaskDelete(t[i]);

  for (uint32_t i = 0; i < 3; i++) {                 /* now switches by ECALL only, and the tick in between */
    rounds[i] = 0;
    t[i] = start(yield_code, i, LOW);
  }
  vTaskDelay(TICKS(10));
  enough = grows_to(&rounds[0], 21) && grows_to(&rounds[1], 21) && grows_to(&rounds[2], 21);
  check(5, differences == 0 && enough);
  for (int i = 0; i < 3; i++) vTaskDelete(t[i]);
}

/* --- Queue ------------------------------------------------------------------------------------------------ */
#define ITEMS 200u
#define SLOTS 4u
typedef struct { uint32_t number, value; } item_t;
static QueueHandle_t queue;
static volatile uint32_t received, wrong, was_full, was_empty;

static uint32_t value_of(uint32_t n) { return (n + 1) * 0x9E3779B1u; }

static void send_code(void *p)
{
  (void)p;
  for (uint32_t i = 0; i < ITEMS; i++) {
    item_t item = {i, value_of(i)};
    if (xQueueSend(queue, &item, 0) == pdPASS) continue;
    was_full++;
    xQueueSend(queue, &item, portMAX_DELAY);
  }
  vTaskDelete(NULL);
}

static void receive_code(void *p)
{
  (void)p;
  for (uint32_t i = 0; i < ITEMS; i++) {
    item_t item = {0, 0};
    if (xQueueReceive(queue, &item, 0) != pdPASS) {
      was_empty++;
      xQueueReceive(queue, &item, portMAX_DELAY);
    }
    if (item.number != i || item.value != value_of(i)) wrong++;
    received++;
  }
  vTaskDelete(NULL);
}

static void test_queue(void)
{
  queue = xQueueCreate(SLOTS, sizeof(item_t));
  configASSERT(queue);
  start(receive_code, 0, HIGH);                      /* finds the queue empty every time */
  start(send_code, 0, MID);
  check(6, reaches(&received, ITEMS) && !wrong && was_empty == ITEMS && was_full == 0);
  if (received != ITEMS) return;                     /* the two tasks still use the queue */
  received = was_empty = 0;
  start(receive_code, 0, MID);
  start(send_code, 0, HIGH);                         /* finds it full after the first four */
  check(7, reaches(&received, ITEMS) && !wrong && was_empty == 0 && was_full == ITEMS - SLOTS);
  if (received == ITEMS) vQueueDelete(queue);
}

/* --- Priority inheritance ----------------------------------------------------------------------------------- */
static SemaphoreHandle_t mutex;
static TaskHandle_t mid_task, high_task;
static volatile uint32_t steps, inherited, returned;
static volatile char order[16];

static void step(char c)
{
  uint32_t n = steps;
  if (n >= sizeof order - 1) return;
  order[n] = c;
  steps = n + 1;                                     /* last: the task that waits for it looks at order[] then */
}

static void low_code(void *p)
{
  (void)p;
  xSemaphoreTake(mutex, portMAX_DELAY);
  step('a');
  xTaskNotifyGive(high_task);                        /* runs at once and waits for the mutex */
  inherited = uxTaskPriorityGet(NULL);
  step('c');
  xTaskNotifyGive(mid_task);                         /* ready, but has to wait for the mutex as well */
  step('d');
  xSemaphoreGive(mutex);
  returned = uxTaskPriorityGet(NULL);
  step('g');
  vTaskDelete(NULL);
}

static void mid_code(void *p)
{
  (void)p;
  ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
  step('f');
  vTaskDelete(NULL);
}

static void high_code(void *p)
{
  (void)p;
  ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
  step('b');
  xSemaphoreTake(mutex, portMAX_DELAY);
  step('e');
  xSemaphoreGive(mutex);
  vTaskDelete(NULL);
}

static void test_inheritance(void)
{
  static const char want[] = "abcdefg";
  int same = 1;
  mutex = xSemaphoreCreateMutex();
  configASSERT(mutex);
  high_task = start(high_code, 0, HIGH);
  mid_task = start(mid_code, 0, MID);
  start(low_code, 0, LOW);
  same &= reaches(&steps, sizeof want - 1);
  for (unsigned i = 0; i < sizeof want; i++) same &= order[i] == want[i];
  check(8, same);
  check(9, inherited == HIGH && returned == LOW);
  vSemaphoreDelete(mutex);
}

/* --- Time --------------------------------------------------------------------------------------------------- */
static volatile uint32_t fired[2];

static void timer_code(TimerHandle_t t) { fired[(uint32_t)pvTimerGetTimerID(t)]++; }

static void test_timers(void)
{
  TimerHandle_t every3 = xTimerCreate("every3", 3, pdTRUE, (void *)0, timer_code);
  TimerHandle_t once5 = xTimerCreate("once5", 5, pdFALSE, (void *)1, timer_code);
  configASSERT(every3 && once5);
  vTaskDelay(1);
  uint32_t before = xTaskGetTickCount();
  xTimerStart(every3, 0);
  xTimerStart(once5, 0);
  uint32_t after = xTaskGetTickCount();               /* the same tick, unless ticks are very short */
  vTaskDelay(32);
  uint32_t now = xTaskGetTickCount();
  check(10, fired[0] >= (now - after) / 3 && fired[0] <= (now - before) / 3 && fired[1] == 1);
  xTimerDelete(every3, 0);
  xTimerDelete(once5, 0);
}

/* No tick may come inside a critical section, and none may be lost by one that is longer than three ticks. */
static void test_long_critical_section(void)
{
  vTaskDelay(1);
  taskENTER_CRITICAL();
  uint32_t from = MTIME, before = xTaskGetTickCount();
  while (MTIME - from < 3 * TICK_CYCLES) { }
  uint32_t inside = xTaskGetTickCount();
  taskEXIT_CRITICAL();
  while (MTIME - from < 3 * TICK_CYCLES + TICK_CYCLES / 2) { }
  check(11, inside == before && xTaskGetTickCount() == before + 3);
}

static int interrupts_on(void)
{
  uint32_t mstatus;
  __asm__ volatile("csrr %0, mstatus" : "=r"(mstatus));
  return mstatus >> 3 & 1;
}

/* A task gives the processor away inside a critical section. The next task runs with interrupts on, and the
   first one comes back to find them off, as it left them. */
static volatile uint32_t other_ran, other_right;

static void other_code(void *p)
{
  (void)p;
  for (;;) {
    ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
    int right = interrupts_on();
    taskENTER_CRITICAL();
    right &= !interrupts_on();
    taskEXIT_CRITICAL();
    right &= interrupts_on();
    uint32_t from = MTIME, tick = xTaskGetTickCount();
    while (MTIME - from < TICK_CYCLES + TICK_CYCLES / 2) { }
    right &= xTaskGetTickCount() != tick;
    other_right += (uint32_t)right;
    other_ran++;
  }
}

static void test_yield_in_critical_section(void)
{
  int right = 1;
  TaskHandle_t t = start(other_code, 0, ISR_TASK);                     /* runs at once, up to its wait */
  for (uint32_t i = 1; i <= 5; i++) {
    taskENTER_CRITICAL();
    xTaskNotifyGive(t);                                                /* a higher priority: it runs in here */
    uint32_t from = MTIME, tick = xTaskGetTickCount();
    right &= other_ran == i && !interrupts_on();
    while (MTIME - from < TICK_CYCLES + TICK_CYCLES / 2) { }
    right &= xTaskGetTickCount() == tick;
    taskEXIT_CRITICAL();
    right &= interrupts_on();
  }
  check(12, right);
  check(13, other_right == 5);
  vTaskDelete(t);
}

/* The time of the next tick that is at least `before` cycles and some more away. */
static uint32_t next_tick(uint32_t before)
{
  extern uint64_t ullNextTime;                                         /* the port: the tick after the next */
  for (int i = 0; i < 100; i++) {
    uint32_t due = (uint32_t)ullNextTime - TICK_CYCLES;
    if ((int32_t)(due - MTIME) > (int32_t)(before + TICK_CYCLES / 8)) return due;
    vTaskDelay(1);
  }
  put_text("a tick is too short for this test with this memory\n");
  finish(1);
}

/* How many ticks there have been since the one at `due`, by the hardware clock. Returns well between two ticks, so
   that none is on its way and the kernel's count has to agree. */
static uint32_t ticks_since(uint32_t due)
{
  uint32_t t;
  do t = MTIME - due;
  while (t >> 31 || t % TICK_CYCLES < TICK_CYCLES / 4 || t % TICK_CYCLES > TICK_CYCLES / 2);
  return t / TICK_CYCLES;
}

/* The software interrupt is raised by a store of the task, one cycle earlier each time. With one-cycle memories the
   store is due behind the tick in the first passes, so that it waits until the tick is served. Once the two meet, and
   in the others the tick comes while the software interrupt is served. */
static void test_two_interrupts(void)
{
  uint32_t soft = soft_seen, up = woken;
  int right = 1;
  for (uint32_t i = 0; i < 60; i++) {
    uint32_t due = next_tick(60), tick = xTaskGetTickCount();
    store_at(due + 10 - i, &MSIP, 1);
    uint32_t more = ticks_since(due);
    right &= xTaskGetTickCount() == tick + 1 + more && woken == up + i + 1;
  }
  check(14, right && soft_seen - soft == 60);
}

/* The yield, or the semaphore that wakes a task of higher priority, begins one cycle earlier each time and the tick
   stays, so that it comes in every cycle of the way into the kernel, through it and out again. */
#define SWEEP 700                                                      /* cycles, a multiple of the step below */
static SemaphoreHandle_t signal;
static volatile uint32_t passes, answers;

static void pass_code(void *p)
{
  (void)p;
  for (;;) {
    passes++;
    taskYIELD();
  }
}

static void answer_code(void *p)
{
  (void)p;
  for (;;) {
    xSemaphoreTake(signal, portMAX_DELAY);
    answers++;
  }
}

static void test_tick_during_a_switch(void)
{
  uint32_t dummy, once = 0;
  int right = 1;
  signal = xSemaphoreCreateBinary();
  configASSERT(signal);
  TaskHandle_t a = start(answer_code, 0, ISR_TASK), t = start(pass_code, 0, CONTROL);
  const uint32_t step = TICK_CYCLES > 20000 ? 7 : 1;                   /* a long tick makes this a long test */
  for (uint32_t n = 0; n < 2 * SWEEP / step; n++) {
    uint32_t i = n / 2 * step, yields = n & 1;                         /* both ways at every distance i */
    uint32_t due = next_tick(i), tick = xTaskGetTickCount(), before = passes;
    store_at(due - i, &dummy, 0);                                      /* only for the wait */
    if (yields) {
      taskYIELD();
    } else {
      xSemaphoreGive(signal);
    }
    uint32_t more = ticks_since(due);
    right &= xTaskGetTickCount() == tick + 1 + more;
    /* The yield and the tick each give the other task a turn. If the tick comes while the yield is in the kernel,
       it is taken before the other task's first instruction and there is no turn. A single one is what happens
       without the yield, so it has to be rare. */
    if (yields) once += passes - before == 1;
  }
  check(21, right && answers == SWEEP / step && once < SWEEP / step / 4);
  vTaskDelete(a);
  vTaskDelete(t);
  vSemaphoreDelete(signal);
}

static void test_software_interrupt(void)
{
  uint32_t soft = soft_seen, up = woken;
  measuring = 1;
  for (uint32_t i = 0; i < 50; i++) {
    for (volatile uint32_t d = i * 7 % 23; d; d--) { }                 /* another moment every time */
    stamp = cycles();
    MSIP = 1;
    for (int wait = 0; wait < 1000 && woken == up + i; wait++) { }
  }
  check(15, soft_seen - soft == 50 && woken - up == 50);
}

static void test_exception(void)
{
  exception_expected = 1;
  __asm__ volatile(".word 0");                                        /* not an instruction */
  check(16, exception_expected == 0 && exception_cause == 2);
}

/* --- What it costs ------------------------------------------------------------------------------------------ */
static range_t yield_cost, give_to_task, tick_cost, tick_to_task;
static volatile uint32_t last;

static void partner_code(void *p)
{
  (void)p;
  for (;;) {
    note(&yield_cost, cycles() - stamp);
    taskYIELD();
  }
}

static void taker_code(void *p)
{
  (void)p;
  for (;;) {
    xSemaphoreTake(signal, portMAX_DELAY);
    note(&give_to_task, cycles() - stamp);
  }
}

static void clock_code(void *p)
{
  (void)p;
  for (;;) last = cycles();
}

static void quitter_code(void *p)
{
  (void)p;
  vTaskDelete(NULL);
}

/* Comes first, because the other tests need ticks that are long against a switch: below about six of them the
   interrupts take the time that the tasks need. */
static void measure_switches(void)
{
  /* From a read of the cycle counter before ECALL in one task to one behind the ECALL in another. */
  TaskHandle_t t = start(partner_code, 0, CONTROL);
  __asm__ volatile("csrc mie, %0" :: "r"(0x80));                      /* without ticks, which are made up for later */
  stamp = cycles();
  taskYIELD();                                                        /* the first one starts the task */
  yield_cost.n = 0;
  for (int i = 0; i < 100; i++) {
    stamp = cycles();
    taskYIELD();
  }
  vTaskDelete(t);

  /* The same for a semaphore that a task of higher priority is waiting for. */
  signal = xSemaphoreCreateBinary();
  configASSERT(signal);
  t = start(taker_code, 0, ISR_TASK);
  for (int i = 0; i < 20; i++) {
    stamp = cycles();
    xSemaphoreGive(signal);
  }
  vTaskDelete(t);
  vSemaphoreDelete(signal);
  __asm__ volatile("csrs mie, %0" :: "r"(0x80));

  if (TICK_CYCLES < 6 * yield_cost.most) {
    put_text("ticks too short: ");
    put_number(TICK_CYCLES);
    show(" cycles, and a switch takes ", &yield_cost);
    finish(1);
  }
  next_tick(0);                                                       /* until the ticks are made up for */
}

static void measure_ticks(void)
{
  /* What a tick adds to one pass of a loop that reads the cycle counter, with no other task to run. The tick comes
     before or after the counter is read, so it is in the pass that notices it or in the next one. */
  uint32_t usual = 0, with_tick = 0, prev = cycles(), seen = ticks_seen;
  while (tick_cost.n < 20) {
    uint32_t now = cycles(), pass = now - prev, ticks = ticks_seen;
    prev = now;
    if (with_tick) {
      note(&tick_cost, (pass > with_tick ? pass : with_tick) - usual);
      with_tick = 0;
    } else if (ticks != seen) {
      if (usual) with_tick = pass;
    } else {
      usual = pass;
    }
    seen = ticks;
  }

  /* From the last read of the counter in a task of low priority to the first in the one that the tick wakes. */
  TaskHandle_t t = start(clock_code, 0, LOW);
  vTaskDelay(1);
  for (int i = 0; i < 20; i++) {
    vTaskDelay(1);
    note(&tick_to_task, cycles() - last);
  }
  vTaskDelete(t);
}

static void control(void *p)
{
  (void)p;
  size_t heap = xPortGetFreeHeapSize();
  isr_task = start(isr_code, 0, ISR_TASK);
  size_t heap_with_isr = xPortGetFreeHeapSize();
  __asm__ volatile("csrs mie, %0" :: "r"(8));                          /* the software interrupt */
  measure_switches();
  vTaskDelay(1);
  uint32_t time0 = MTIME, tick0 = xTaskGetTickCount(), seen0 = ticks_seen;

  test_switching();
  test_queue();
  test_inheritance();
  test_timers();
  test_long_critical_section();
  test_yield_in_critical_section();
  test_two_interrupts();
  test_tick_during_a_switch();
  test_software_interrupt();
  test_exception();
  measure_ticks();

  /* The tick of the kernel, the hook and the hardware clock agree over the whole run. */
  vTaskDelay(1);
  uint32_t ticks = xTaskGetTickCount() - tick0, late = MTIME - time0 - ticks * TICK_CYCLES + TICK_CYCLES / 4;
  check(17, late < TICK_CYCLES / 2);
  check(18, ticks_seen - seen0 == ticks);

  check(20, wrong_stack == 0 && MTIME_HIGH == 1);

  /* The memory of a task that deletes itself comes back when the idle task runs. */
  for (int i = 0; i < 20; i++) {
    start(quitter_code, 0, LOW);
    vTaskDelay(2);
  }
  check(19, heap > heap_with_isr && xPortGetFreeHeapSize() == heap_with_isr);

  show("switch by a task itself, to the next task: ", &yield_cost);
  show("semaphore, from the call to the task it wakes: ", &give_to_task);
  show("tick that wakes no task: ", &tick_cost);
  show("tick, from one task to the task it wakes: ", &tick_to_task);
  show("software interrupt, from the store to the woken task: ", &interrupt_to_task);
  put_number(ticks);
  put_text(" ticks, ");
  put_number(soft_seen);
  put_text(" software interrupts\n");
  put_text(failed ? "kernel test FAILED\n" : "kernel test passed\n");
  finish(failed != 0);
}

int main(void)
{
  /* The low word of the clock overflows during the run, while the tests are going on. */
  MTIME_HIGH = 0;
  MTIME = 0u - 60 * TICK_CYCLES;
  use_kernel_traps();
  put_text("\nFreeRTOS " tskKERNEL_VERSION_NUMBER " on rvp, ");
  put_number(configCPU_CLOCK_HZ);
  put_text(" Hz, ");
  put_number(TICK_CYCLES);
  put_text(" cycles in a tick\n");
  configASSERT(xTaskCreate(control, "control", 2 * configMINIMAL_STACK_SIZE, NULL, CONTROL, NULL) == pdPASS);
  vTaskStartScheduler();
  finish(1);                                                          /* only without memory for the idle task */
}
