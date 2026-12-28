// md-touch4's eeprom.c, and how the cartridge is wired, as machine.v's ee_wires has it
#include "eeprom.c"

uint32_t eeprom_wires(int *scl, int *sda, int *out)
{
    *scl = e.scl;
    *sda = e.sda;
    *out = e.out;
    const wiring_t *w = e.w;
    return w ? (uint32_t)w->address << 30 | (w->size - 1u) << 17 | (w->page - 1u) << 12 | w->scl << 8 | w->sda_in << 4 | w->sda_out : 0;
}
