/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Headless command-line front end for Linux / Android (adb shell, Termux, CI):
     winvm --bios code.fd --vars vars.fd [--disk img] [--disk2 img] [--ram MB] [--cpus N]
           [--seconds N] [--screenshot out.png] [--screenshot-after N] [--no-net] [--log] */
#define _GNU_SOURCE
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "winvm.h"

static volatile int done;
static void on_exit_cb(int reason) {
    fprintf(stderr, "winvm: guest exited (%s)\n", hv_winvm_reason_name(reason));
    done = 1;
}
static void on_sig(int s) { (void)s; done = 1; }

static void usage(const char *a0) {
    fprintf(stderr,
            "usage: %s --bios code.fd --vars vars.fd [--disk img] [--disk2 img] [--ram MB] [--cpus N]\n"
            "          [--seconds N] [--screenshot out.png] [--screenshot-after N] [--no-net] [--log]\n", a0);
}

int main(int argc, char **argv) {
    HvWinVmConfig cfg = {.ncpus = 1, .ram_mb = 2048, .no_net = 1};
    const char *shot = NULL;
    int seconds = 0, shot_after = 0;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        const char *v = i + 1 < argc ? argv[i + 1] : NULL;
        if (!strcmp(a, "--bios") && v) cfg.code_fd = argv[++i];
        else if (!strcmp(a, "--vars") && v) cfg.vars_fd = argv[++i];
        else if (!strcmp(a, "--disk") && v) cfg.disk0 = argv[++i];
        else if (!strcmp(a, "--disk2") && v) cfg.disk1 = argv[++i];
        else if (!strcmp(a, "--ram") && v) cfg.ram_mb = strtoull(argv[++i], NULL, 0);
        else if (!strcmp(a, "--cpus") && v) cfg.ncpus = atoi(argv[++i]);
        else if (!strcmp(a, "--jit-mb") && v) cfg.jit_bytes = (size_t)strtoull(argv[++i], NULL, 0) << 20;
        else if (!strcmp(a, "--seconds") && v) seconds = atoi(argv[++i]);
        else if (!strcmp(a, "--screenshot") && v) shot = argv[++i];
        else if (!strcmp(a, "--screenshot-after") && v) shot_after = atoi(argv[++i]);
        else if (!strcmp(a, "--no-net")) cfg.no_net = 1;
        else if (!strcmp(a, "--net")) cfg.no_net = 0;
        else if (!strcmp(a, "--log")) cfg.log = 1;
        else if (!strcmp(a, "--stats") && v) cfg.stats_interval = atoi(argv[++i]);
        else { usage(argv[0]); return 2; }
    }
    if (!cfg.code_fd || !cfg.vars_fd) { usage(argv[0]); return 2; }
    char err[256] = "";
    if (hv_winvm_create(&cfg, err, sizeof err) != 0) {
        fprintf(stderr, "winvm: %s\n", err);
        return 1;
    }
    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);
    hv_winvm_start(1, on_exit_cb);
    time_t t0 = time(NULL);
    int shot_done = 0;
    while (!done) {
        usleep(200000);
        int el = (int)(time(NULL) - t0);
        if (shot && !shot_done && shot_after > 0 && el >= shot_after) {
            int rc = hv_winvm_save_png(shot);
            uint32_t w = 0, h = 0;
            hv_winvm_display_size(&w, &h);
            fprintf(stderr, "winvm: screenshot %s at %ds (%ux%u, rc=%d)\n", shot, el, w, h, rc);
            shot_done = 1;
        }
        if (seconds && el >= seconds) break;
    }
    if (shot && !shot_done) {
        int rc = hv_winvm_save_png(shot);
        uint32_t w = 0, h = 0;
        hv_winvm_display_size(&w, &h);
        fprintf(stderr, "winvm: final screenshot %s (%ux%u, rc=%d)\n", shot, w, h, rc);
    }
    hv_winvm_stop();
    usleep(300000);
    return 0;
}
