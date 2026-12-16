// Modified for Tesseract: exit when the parent process exits.
// Added for Tesseract (not part of upstream mediaremote-adapter, BSD 3-Clause).

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <stdlib.h>
#import <unistd.h>

#import "adapter/parent_watch.h"

static dispatch_source_t g_parentWatch = NULL;

void mra_exit_with_parent(void) {
    pid_t parent = getppid();
    if (parent <= 1) {
        exit(0);
    }
    if (g_parentWatch) {
        return;
    }
    g_parentWatch = dispatch_source_create(
        DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)parent, DISPATCH_PROC_EXIT,
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    if (!g_parentWatch) {
        return;
    }
    // _exit, not exit: this runs on a dispatch queue while the main thread is in the stream's run
    // loop, and exit() would run atexit handlers and C++/ObjC teardown concurrently with it.
    dispatch_source_set_event_handler(g_parentWatch, ^{
        _exit(0);
    });
    dispatch_resume(g_parentWatch);
    // The parent may have exited between getppid() and the source starting.
    if (getppid() != parent) {
        exit(0);
    }
}
