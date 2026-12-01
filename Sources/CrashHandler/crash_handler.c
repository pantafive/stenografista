#include "crash_handler.h"
#include <unistd.h>
#include <string.h>
#include <time.h>

static volatile int g_crash_fd = -1;

static char g_app_state[512] = "unknown";

static const char *signal_name(int sig) {
    switch (sig) {
        case SIGSEGV: return "SIGSEGV";
        case SIGABRT: return "SIGABRT";
        case SIGBUS:  return "SIGBUS";
        case SIGFPE:  return "SIGFPE";
        case SIGILL:  return "SIGILL";
        case SIGTRAP: return "SIGTRAP";
        default:      return "UNKNOWN";
    }
}

// Write a string to the crash fd. Signal-safe (write is async-signal-safe).
static void write_str(const char *s) {
    if (g_crash_fd < 0) return;
    size_t len = 0;
    const char *p = s;
    while (*p++) len++;
    write(g_crash_fd, s, len);
}

// Write an integer as decimal string. Signal-safe. Handles INT_MIN correctly.
static void write_int(int val) {
    char buf[32];
    int neg = 0;
    unsigned int uval;
    if (val < 0) { neg = 1; uval = -(unsigned int)val; }
    else { uval = (unsigned int)val; }
    int i = sizeof(buf) - 1;
    buf[i] = '\0';
    do {
        buf[--i] = '0' + (char)(uval % 10);
        uval /= 10;
    } while (uval > 0 && i > 0);
    if (neg && i > 0) buf[--i] = '-';
    write_str(&buf[i]);
}

// The actual signal handler. Must be async-signal-safe.
static void crash_signal_handler(int sig) {
    if (g_crash_fd < 0) {
        signal(sig, SIG_DFL);
        raise(sig);
        return;
    }

    write_str("=== CRASH REPORT ===\n");
    write_str("Signal: ");
    write_str(signal_name(sig));
    write_str(" (");
    write_int(sig);
    write_str(")\n");

    // Timestamp (seconds since epoch — formatting not signal-safe)
    time_t now = time(NULL);
    write_str("Unix timestamp: ");
    char tbuf[32];
    int ti = sizeof(tbuf) - 1;
    tbuf[ti] = '\0';
    long long tv = (long long)now;
    int tneg = 0;
    if (tv < 0) { tneg = 1; tv = -tv; }
    do {
        tbuf[--ti] = '0' + (int)(tv % 10);
        tv /= 10;
    } while (tv > 0 && ti > 0);
    if (tneg && ti > 0) tbuf[--ti] = '-';
    write_str(&tbuf[ti]);
    write_str("\n");

    write_str("Status: CRASHED\n");
    write_str("\n");

    write_str("--- App State at Crash ---\n");
    write_str(g_app_state);
    write_str("\n\n");

    write_str("Note: This is a minimal crash report written by a signal handler.\n");
    write_str("Stack trace and detailed context are not available from signal handlers.\n");
    write_str("Check system crash logs: ~/Library/Logs/DiagnosticReports/\n");
    write_str("Or run: log show --predicate 'process == \"stenografista\"' --last 5m\n");

    fsync(g_crash_fd);
    close(g_crash_fd);
    g_crash_fd = -1;

    signal(sig, SIG_DFL);
    raise(sig);
}

void crash_handler_install(int fd) {
    g_crash_fd = fd;

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = crash_signal_handler;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESETHAND;

    sigaction(SIGSEGV, &sa, NULL);
    sigaction(SIGABRT, &sa, NULL);
    sigaction(SIGBUS, &sa, NULL);
    sigaction(SIGFPE, &sa, NULL);
    sigaction(SIGILL, &sa, NULL);
    sigaction(SIGTRAP, &sa, NULL);
}

void crash_handler_set_app_state(const char *state) {
    if (state == NULL) return;
    size_t i;
    for (i = 0; i < 511 && state[i] != '\0'; i++) {
        g_app_state[i] = state[i];
    }
    g_app_state[i] = '\0';
}
