// md-touch4's sound.c, and a look at its FM timers, for the machine that goes on from its state
#include "sound.c"

void sound_timers(int *ra, int *ta, int *tb, int *tc, int *flags, int *na, int *nb)
{
    timers_to(0);
    *ra = timer.reg[1] << 8 | timer.reg[0];
    *ta = timer.a;
    *tb = timer.b;
    *tc = timer.control & 15;
    *flags = timer.flags;
    *na = (timer.a - timer.start_a) & 1023;
    *nb = (timer.b * 16 - timer.start_b) & 4095;
}
