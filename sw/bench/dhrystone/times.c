#include <stdint.h>
#include "sys/times.h"
uint32_t cycles(void);

int times(struct tms *t)
{
  t->tms_utime = (long)cycles();
  return 0;
}
