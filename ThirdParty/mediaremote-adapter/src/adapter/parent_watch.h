// Modified for Tesseract: exit when the parent process exits.
// Added for Tesseract (not part of upstream mediaremote-adapter, BSD 3-Clause).

#ifndef PARENT_WATCH_H
#define PARENT_WATCH_H

// Exits the process (exit(0)) when the parent process exits. Event-driven:
// a dispatch process source, no polling. If the parent is already gone
// (getppid() == 1) it exits at once.
void mra_exit_with_parent(void);

#endif
