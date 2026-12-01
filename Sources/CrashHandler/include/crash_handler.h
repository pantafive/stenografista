#ifndef CRASH_HANDLER_H
#define CRASH_HANDLER_H

#include <signal.h>

void crash_handler_install(int fd);

void crash_handler_set_app_state(const char *state);

#endif
