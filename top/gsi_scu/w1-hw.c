/* 1-Wire driver from wrpc-import, with the controller base set at runtime.
 *
 * board.h maps BASE_ONEWIRE to the 1-wire controller inside the WR core.
 * Since WR core v5 the user LM32 can't reach it, so main.c sets
 * BASE_ONEWIRE to the user 1-wire controller found via SDB.
 */
#include <stdint.h>
#include <unistd.h>
#include <board.h>
#include "aux.h"

#undef BASE_ONEWIRE
unsigned char *BASE_ONEWIRE;

#include "../../modules/lm32-include/wrpc-import/dev/w1-hw.c"

/* replaces the deprecated wrpc-import/lib/usleep.c (needed by w1.c) */
int usleep(useconds_t usec)
{
  return uwait(usec);
}
