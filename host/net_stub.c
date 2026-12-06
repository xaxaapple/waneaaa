/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Networking placeholder (no libslirp): the guest's NIC is present but nothing is behind it.
   Used for headless smoke tests; real builds link host/net_slirp.c. */
#include "net_slirp.h"

uint64_t hv_net_tx_frames, hv_net_rx_frames;
void hv_net_set_share_socket(const char *path) { (void)path; }
int hv_net_attach(HvMachine *m, HvVirtioNet *n) { (void)m; (void)n; return -1; }
void hv_net_poll(void) {}
void hv_net_add_hostfwd(int host_port, int guest_port) { (void)host_port; (void)guest_port; }
