/* Configuration of the FreeRTOS kernel for this core (docs/freertos.md). CPU_HZ and HEAP_BYTES
   come from the build (scripts/freertos.py). */
#ifndef FREERTOS_CONFIG_H
#define FREERTOS_CONFIG_H

/* The timer block of rvp_full_top (docs/spec.md section 4.7). mtime counts clock cycles. */
#define configMTIME_BASE_ADDRESS                (0x0200BFF8UL)
#define configMTIMECMP_BASE_ADDRESS             (0x02004000UL)
#define configCPU_CLOCK_HZ                      (CPU_HZ)
#define configTICK_RATE_HZ                      (1000)
#define configISR_STACK_SIZE_WORDS              (256)

#define configUSE_PREEMPTION                    1
#define configUSE_TIME_SLICING                  1
#define configMAX_PRIORITIES                    (7)
#define configMINIMAL_STACK_SIZE                (128)          /* words; a context is 31 of them */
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
#define configTIMER_QUEUE_LENGTH                20
#define configTIMER_TASK_STACK_DEPTH            (2 * configMINIMAL_STACK_SIZE)

#define configSUPPORT_DYNAMIC_ALLOCATION        1
#define configTOTAL_HEAP_SIZE                   ((size_t)(HEAP_BYTES))
#define configUSE_MALLOC_FAILED_HOOK            1
#define configCHECK_FOR_STACK_OVERFLOW          2

#define configSUPPORT_STATIC_ALLOCATION         0

#define INCLUDE_vTaskDelete                     1
#define INCLUDE_vTaskDelay                      1
#define INCLUDE_vTaskSuspend                    1
#define INCLUDE_uxTaskPriorityGet               1

#ifndef __ASSEMBLER__
void assert_failed(const char *file, int line) __attribute__((noreturn));
#endif
#define configASSERT(x)                         do { if (!(x)) assert_failed(__FILE_NAME__, __LINE__); } while (0)

#endif
