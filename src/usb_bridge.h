#ifndef USB_BRIDGE_H
#define USB_BRIDGE_H

#include <stdint.h>

int usb_open_ctouch(void);
int usb_read_pipe(uint8_t *buf, uint32_t *size);
void usb_abort_and_close(void);
void cursor_enable_background_hide(void);

#endif
