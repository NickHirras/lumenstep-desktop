// SPDX-License-Identifier: GPL-2.0-or-later
// Exercise the exact port.inc applied to xhci-plat against a simulated hub.
#include <linux/usb/ch11.h>
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>

typedef uint16_t u16;
#define le16_to_cpu(x) (x)
#define HCD_USB3 3
#define SetPortFeature 1
#define ClearPortFeature 2
#define GetPortStatus 3
#define dev_info(...)
#define dev_warn(...)
#define of_machine_is_compatible(x) supported
#define msleep(x) ((void)0)
#define usb_hub_find_child(a,b) (&target)

struct usb_device {
    int reset_resume, persist_enabled;
    struct { u16 idVendor, idProduct; } descriptor;
} target = {1, 1, {0x154b, 0xf017}};
struct usb_hcd { int speed; };
static int resets, reads, clears, supported = 1;
static u16 first = 0x263, next = 0x203;

static int xhci_hub_control(struct usb_hcd *h, int req, int val, int idx, char *b, int size)
{
    if (req == GetPortStatus)
        ((struct usb_port_status *)b)->wPortStatus = reads++ ? next : first;
    if (req == SetPortFeature && val == USB_PORT_FEAT_BH_PORT_RESET)
        resets++;
    if (req == ClearPortFeature && val == USB_PORT_FEAT_C_BH_PORT_RESET)
        clears++;
    return 0;
}

#include "port.inc"

static int run(void)
{
    struct usb_hcd h = {HCD_USB3};
    resets = reads = clears = 0;
    return rp60_hub_control(&h, SetPortFeature, USB_PORT_FEAT_LINK_STATE, 1, NULL, 0);
}

int main(void)
{
    assert(!run() && resets == 1 && reads == 2 && clears == 1);
    next = 0x263;
    assert(run() == -ETIMEDOUT && resets == 1 && reads == 51 && !clears);
    next = 0x200;
    assert(run() == -ENODEV && !clears);
    first = 0x203;
    assert(!run() && !resets);
    first = 0x263;
    supported = 0;
    assert(!run() && !reads);
    supported = 1;
    target.persist_enabled = 0;
    assert(!run() && !reads);
    target.persist_enabled = 1;
    target.reset_resume = 0;
    assert(!run() && !reads);
    target.reset_resume = 1;
    target.descriptor.idProduct = 0x5581;
    assert(!run() && !reads);
    puts("Recovery, timeout, disconnect and bypass checks passed");
}
