/* The standard test tasks of the FreeRTOS distribution, 24 modules at the same time (docs/freertos.md). The modules
   are used as they are. Each one checks itself while it runs; a task of the highest priority asks all of them
   several times whether they found an error or stopped. */
#include "FreeRTOS.h"
#include "task.h"
#include "timers.h"
#include "AbortDelay.h"
#include "BlockQ.h"
#include "EventGroupsDemo.h"
#include "GenQTest.h"
#include "IntSemTest.h"
#include "MessageBufferDemo.h"
#include "PollQ.h"
#include "QPeek.h"
#include "QueueOverwrite.h"
#include "QueueSet.h"
#include "QueueSetPolling.h"
#include "StaticAllocation.h"
#include "StreamBufferDemo.h"
#include "StreamBufferInterrupt.h"
#include "TaskNotify.h"
#include "TaskNotifyArray.h"
#include "TimerDemo.h"
#include "blocktim.h"
#include "countsem.h"
#include "death.h"
#include "dynamic.h"
#include "integer.h"
#include "recmutex.h"
#include "semtest.h"
#include "platform.h"

/* Ticks from one question to the next, and how many times all modules have to answer that they are fine. The longest
   pass through a module's tests takes about 2,100 ticks. MessageBufferDemo depends on processor time instead: its
   first pass needs up to 24 million cycles with one-cycle memories. Some modules show an error or a stall only at the
   question after the next one, so there have to be three. */
#define ROUND_TICKS 3000
#define ROUNDS 3

static void start_timers(void)          { vStartTimerDemoTask(50); }
static BaseType_t timers_fine(void)     { return xAreTimerDemoTasksStillRunning(ROUND_TICKS); }
static void start_blocking_queues(void) { vStartBlockingQueueTasks(tskIDLE_PRIORITY + 2); }
static void start_generic_queues(void)  { vStartGenericQueueTasks(tskIDLE_PRIORITY); }
static void start_messages(void)        { vStartMessageBufferTasks(configMINIMAL_STACK_SIZE); }
static void start_polled_queues(void)   { vStartPolledQueueTasks(tskIDLE_PRIORITY + 1); }
static void start_overwrite(void)       { vStartQueueOverwriteTask(tskIDLE_PRIORITY); }
static void start_integer(void)         { vStartIntegerMathTasks(tskIDLE_PRIORITY); }
static void start_semaphores(void)      { vStartSemaphoreTasks(tskIDLE_PRIORITY + 1); }
static void start_suicidal(void)        { vCreateSuicidalTasks(tskIDLE_PRIORITY + 3); }

static const struct {
  const char *name;
  void (*start)(void);
  BaseType_t (*fine)(void);
  void (*in_tick)(void);                /* its part in the tick interrupt */
} module[] = {
  {"TimerDemo", start_timers, timers_fine, vTimerPeriodicISRTests},
  {"AbortDelay", vCreateAbortDelayTasks, xAreAbortDelayTestTasksStillRunning, 0},
  {"BlockQ", start_blocking_queues, xAreBlockingQueuesStillRunning, 0},
  {"EventGroupsDemo", vStartEventGroupTasks, xAreEventGroupTasksStillRunning, vPeriodicEventGroupsProcessing},
  {"GenQTest", start_generic_queues, xAreGenericQueueTasksStillRunning, 0},
  {"IntSemTest", vStartInterruptSemaphoreTasks, xAreInterruptSemaphoreTasksStillRunning, vInterruptSemaphorePeriodicTest},
  {"MessageBufferDemo", start_messages, xAreMessageBufferTasksStillRunning, 0},
  {"PollQ", start_polled_queues, xArePollingQueuesStillRunning, 0},
  {"QPeek", vStartQueuePeekTasks, xAreQueuePeekTasksStillRunning, 0},
  {"QueueOverwrite", start_overwrite, xIsQueueOverwriteTaskStillRunning, vQueueOverwritePeriodicISRDemo},
  {"QueueSet", vStartQueueSetTasks, xAreQueueSetTasksStillRunning, vQueueSetAccessQueueSetFromISR},
  {"QueueSetPolling", vStartQueueSetPollingTask, xAreQueueSetPollTasksStillRunning, vQueueSetPollingInterruptAccess},
  {"StaticAllocation", vStartStaticallyAllocatedTasks, xAreStaticAllocationTasksStillRunning, 0},
  {"StreamBufferDemo", vStartStreamBufferTasks, xAreStreamBufferTasksStillRunning, vPeriodicStreamBufferProcessing},
  {"StreamBufferInterrupt", vStartStreamBufferInterruptDemo, xIsInterruptStreamBufferDemoStillRunning, vBasicStreamBufferSendFromISR},
  {"TaskNotify", vStartTaskNotifyTask, xAreTaskNotificationTasksStillRunning, xNotifyTaskFromISR},
  {"TaskNotifyArray", vStartTaskNotifyArrayTask, xAreTaskNotificationArrayTasksStillRunning, xNotifyArrayTaskFromISR},
  {"blocktim", vCreateBlockTimeTasks, xAreBlockTimeTestTasksStillRunning, 0},
  {"countsem", vStartCountingSemaphoreTasks, xAreCountingSemaphoreTasksStillRunning, 0},
  {"dynamic", vStartDynamicPriorityTasks, xAreDynamicPriorityTasksStillRunning, 0},
  {"integer", start_integer, xAreIntegerMathsTaskStillRunning, 0},
  {"recmutex", vStartRecursiveMutexTasks, xAreRecursiveMutexTasksStillRunning, 0},
  {"semtest", start_semaphores, xAreSemaphoreTasksStillRunning, 0},
  {"death", start_suicidal, xIsCreateTaskStillRunning, 0},          /* last: it counts the tasks there are */
};
#define MODULES (sizeof module / sizeof *module)

static volatile uint32_t ticks_seen;

void vApplicationTickHook(void)
{
  ticks_seen++;
  for (uint32_t i = 0; i < MODULES; i++)
    if (module[i].in_tick) module[i].in_tick();
}

static void unexpected(const char *what, uint32_t cause)
{
  put_text(what);
  put_number(cause);
  put_text(", FAILED\n");
  finish(1);
}

void freertos_risc_v_application_exception_handler(uint32_t cause) { unexpected("unexpected exception ", cause); }
void freertos_risc_v_application_interrupt_handler(uint32_t cause) { unexpected("unexpected interrupt ", cause); }

static void control_code(void *p)
{
  (void)p;
  uint32_t wrong = 0;
  TickType_t wake = xTaskGetTickCount();
  for (uint32_t r = 1; r <= ROUNDS; r++) {
    vTaskDelayUntil(&wake, ROUND_TICKS);
    uint32_t fine = 0;
    for (uint32_t i = 0; i < MODULES; i++) {
      if (module[i].fine() == pdPASS) {
        fine++;
      } else {
        put_text(module[i].name);
        put_text(" FAILED\n");
        wrong++;
      }
    }
    put_text("after ");
    put_number(xTaskGetTickCount());
    put_text(" ticks, ");
    put_number(uxTaskGetNumberOfTasks());
    put_text(" tasks: ");
    put_number(fine);
    put_text(" of ");
    put_number(MODULES);
    put_text(" modules fine\n");
  }
  if (ticks_seen != xTaskGetTickCount()) {
    put_text("ticks lost, FAILED\n");
    wrong++;
  }
  put_text(wrong ? "standard tasks FAILED\n" : "standard tasks passed\n");
  finish(wrong != 0);
}

int main(void)
{
  use_kernel_traps();
  put_text("FreeRTOS " tskKERNEL_VERSION_NUMBER " on rvp, ");
  put_number(configCPU_CLOCK_HZ / configTICK_RATE_HZ);
  put_text(" cycles in a tick, the standard test tasks\n");
  for (uint32_t i = 0; i < MODULES - 1; i++) module[i].start();
  configASSERT(xTaskCreate(control_code, "control", 2 * configMINIMAL_STACK_SIZE, 0, configMAX_PRIORITIES - 1, 0) == pdPASS);
  module[MODULES - 1].start();
  vTaskStartScheduler();
  return 1;
}
