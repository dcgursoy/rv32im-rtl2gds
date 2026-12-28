/* Configuration of the FreeRTOS kernel for this core (docs/freertos.md). CPU_HZ, HEAP_BYTES and, for the
   standard test tasks, STANDARD_TASKS come from the build (scripts/freertos.py). */
#ifndef FREERTOS_CONFIG_H
#define FREERTOS_CONFIG_H

/* The timer block of rvp_full_top (docs/spec.md section 5.13). mtime counts clock cycles. */
#define configMTIME_BASE_ADDRESS                (0x0200BFF8UL)
#define configMTIMECMP_BASE_ADDRESS             (0x02004000UL)
#define configCPU_CLOCK_HZ                      (CPU_HZ)
#define configTICK_RATE_HZ                      (1000)
#define configISR_STACK_SIZE_WORDS              (256)

#define configUSE_PREEMPTION                    1
#define configUSE_TIME_SLICING                  1
#define configMAX_PRIORITIES                    (7)
#ifdef STANDARD_TASKS
#define configMINIMAL_STACK_SIZE                (256)          /* words; a context is 31 of them */
#else
#define configMINIMAL_STACK_SIZE                (128)
#endif
#define configMAX_TASK_NAME_LEN                 (12)
#define configTICK_TYPE_WIDTH_IN_BITS           TICK_TYPE_WIDTH_32_BITS
#define configIDLE_SHOULD_YIELD                 1
#define configUSE_TICK_HOOK                     1
#define configUSE_IDLE_HOOK                     0

#define configUSE_MUTEXES                       1
#define configUSE_RECURSIVE_MUTEXES             1
#define configUSE_COUNTING_SEMAPHORES           1
#define configUSE_TASK_NOTIFICATIONS            1
#define configUSE_TIMERS                        1
#define configTIMER_TASK_PRIORITY               (configMAX_PRIORITIES - 1)
#ifdef STANDARD_TASKS
#define configTIMER_QUEUE_LENGTH                5              /* the longer, the longer a pass of TimerDemo */
#else
#define configTIMER_QUEUE_LENGTH                20
#endif
#define configTIMER_TASK_STACK_DEPTH            (2 * configMINIMAL_STACK_SIZE)

#define configSUPPORT_DYNAMIC_ALLOCATION        1
#define configTOTAL_HEAP_SIZE                   ((size_t)(HEAP_BYTES))
#define configUSE_MALLOC_FAILED_HOOK            1
#define configCHECK_FOR_STACK_OVERFLOW          2

/* Only the standard test tasks need the rest of the kernel. */
#ifdef STANDARD_TASKS
#define configSUPPORT_STATIC_ALLOCATION         1
#define configKERNEL_PROVIDED_STATIC_MEMORY     1
#define configUSE_QUEUE_SETS                    1
#define configUSE_EVENT_GROUPS                  1
#define configUSE_STREAM_BUFFERS                1
#define configTASK_NOTIFICATION_ARRAY_ENTRIES   3
#define INCLUDE_vTaskPrioritySet                1
#define INCLUDE_xTaskDelayUntil                 1
#define INCLUDE_eTaskGetState                   1
#define INCLUDE_xTaskAbortDelay                 1
#define INCLUDE_xTaskGetHandle                  1
#define INCLUDE_xSemaphoreGetMutexHolder        1
#define INCLUDE_xTimerPendFunctionCall          1
#else
#define configSUPPORT_STATIC_ALLOCATION         0
#endif

#define INCLUDE_vTaskDelete                     1
#define INCLUDE_vTaskDelay                      1
#define INCLUDE_vTaskSuspend                    1
#define INCLUDE_uxTaskPriorityGet               1

#ifndef __ASSEMBLER__
void assert_failed(const char *file, int line) __attribute__((noreturn));
#endif
#define configASSERT(x)                         do { if (!(x)) assert_failed(__FILE_NAME__, __LINE__); } while (0)

#endif
