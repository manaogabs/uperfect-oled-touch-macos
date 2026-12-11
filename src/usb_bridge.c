#include "usb_bridge.h"
#include <dlfcn.h>
#include <stdio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>

static IOUSBInterfaceInterface300 **g_intf = NULL;

void cursor_enable_background_hide(void) {
    typedef int (*CGSConnFn)(void);
    typedef int (*CGSSetPropFn)(int, int, CFStringRef, CFTypeRef);
    CGSConnFn mainConn = (CGSConnFn)dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    CGSSetPropFn setProp = (CGSSetPropFn)dlsym(RTLD_DEFAULT, "CGSSetConnectionProperty");
    if (mainConn && setProp) {
        int cid = mainConn();
        int rc = setProp(cid, cid, CFSTR("SetsCursorInBackground"), kCFBooleanTrue);
        printf("SetsCursorInBackground cid=%d rc=%d\n", cid, rc);
        fflush(stdout);
    }
}

int usb_open_ctouch(void) {
    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBInterfaceClassName);
    io_iterator_t iter = 0;
    IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter);
    io_service_t service;
    IOUSBInterfaceInterface300 **intf = NULL;
    while ((service = IOIteratorNext(iter))) {
        CFNumberRef vidRef = IORegistryEntryCreateCFProperty(service, CFSTR("idVendor"), kCFAllocatorDefault, 0);
        CFNumberRef pidRef = IORegistryEntryCreateCFProperty(service, CFSTR("idProduct"), kCFAllocatorDefault, 0);
        CFNumberRef ifRef  = IORegistryEntryCreateCFProperty(service, CFSTR("bInterfaceNumber"), kCFAllocatorDefault, 0);
        int vid = 0, pid = 0, ifn = -1;
        if (vidRef) { CFNumberGetValue(vidRef, kCFNumberIntType, &vid); CFRelease(vidRef); }
        if (pidRef) { CFNumberGetValue(pidRef, kCFNumberIntType, &pid); CFRelease(pidRef); }
        if (ifRef)  { CFNumberGetValue(ifRef, kCFNumberIntType, &ifn); CFRelease(ifRef); }
        if (vid == 0x0416 && pid == 0xc168 && ifn == 0) {
            IOCFPlugInInterface **plugIn = NULL;
            SInt32 score = 0;
            if (IOCreatePlugInInterfaceForService(service, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &plugIn, &score) == KERN_SUCCESS && plugIn) {
                (*plugIn)->QueryInterface(plugIn, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300), (LPVOID *)&intf);
                (*plugIn)->Release(plugIn);
            }
            IOObjectRelease(service);
            break;
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iter);
    if (!intf) return -1;
    kern_return_t kr = (*intf)->USBInterfaceOpen(intf);
    if (kr != KERN_SUCCESS) kr = (*intf)->USBInterfaceOpenSeize(intf);
    if (kr != KERN_SUCCESS) {
        (*intf)->Release(intf);
        return -2;
    }
    g_intf = intf;
    return 0;
}

int usb_read_pipe(uint8_t *buf, uint32_t *size) {
    if (!g_intf) return -1;
    kern_return_t kr = (*g_intf)->ReadPipe(g_intf, 1, buf, size);
    return (kr == KERN_SUCCESS) ? 0 : (int)kr;
}

void usb_abort_and_close(void) {
    if (g_intf) {
        (*g_intf)->AbortPipe(g_intf, 1);
        (*g_intf)->USBInterfaceClose(g_intf);
        (*g_intf)->Release(g_intf);
        g_intf = NULL;
    }
}
