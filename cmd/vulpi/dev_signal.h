#ifndef VULPI_CLI_DEV_SIGNAL_H
#define VULPI_CLI_DEV_SIGNAL_H

#include <signal.h>
#include <stdint.h>

static volatile sig_atomic_t vulpi_dev_sig_flag = 0;

static void vulpi_dev_set_signal(int32_t sig) {
    vulpi_dev_sig_flag = (sig_atomic_t)sig;
}

static int32_t vulpi_dev_get_signal(void) {
    return (int32_t)vulpi_dev_sig_flag;
}

static void vulpi_dev_clear_signal(void) {
    vulpi_dev_sig_flag = 0;
}

#endif
