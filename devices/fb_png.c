/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Presenter-less framebuffer backend (Linux/Android): the guest's ramfb scanout is a host pointer
   (see fb_display.c); a UI thread polls hv_fb_display_get_frame() and draws it. This file provides
   the symbols the Metal presenter provides on Apple, plus a dependency-free PNG screenshot writer
   (stored deflate blocks) used by the headless CLI and by the app's "screenshot" feature. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "fb_display.h"

void hv_fb_metal_set_layer(HvFbDisplay *fb, void *layer) { (void)fb; (void)layer; }
uint64_t hv_fb_metal_frames(HvFbDisplay *fb) { (void)fb; return 0; }

static uint32_t crc_table[256];
static void crc_init(void) {
    for (uint32_t n = 0; n < 256; n++) {
        uint32_t c = n;
        for (int k = 0; k < 8; k++) c = c & 1 ? 0xedb88320u ^ (c >> 1) : c >> 1;
        crc_table[n] = c;
    }
}
static uint32_t crc_update(uint32_t crc, const uint8_t *p, size_t n) {
    for (size_t i = 0; i < n; i++) crc = crc_table[(crc ^ p[i]) & 0xff] ^ (crc >> 8);
    return crc;
}
static void put32(FILE *f, uint32_t v) {
    uint8_t b[4] = {(uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)v};
    fwrite(b, 1, 4, f);
}
static void chunk(FILE *f, const char *type, const uint8_t *data, uint32_t len) {
    put32(f, len);
    fwrite(type, 1, 4, f);
    if (len) fwrite(data, 1, len, f);
    uint32_t crc = crc_update(0xffffffffu, (const uint8_t *)type, 4);
    if (len) crc = crc_update(crc, data, len);
    put32(f, crc ^ 0xffffffffu);
}

int hv_fb_save_png(HvFbDisplay *fb, const char *path) {
    const uint8_t *px;
    uint32_t w, h, stride;
    if (hv_fb_display_get_frame(fb, &px, &w, &h, &stride) != 0) return -1;
    crc_init();
    size_t row = 1 + (size_t)w * 3;
    size_t raw_len = row * h;
    uint8_t *raw = malloc(raw_len);
    if (!raw) return -1;
    for (uint32_t y = 0; y < h; y++) {
        uint8_t *o = raw + y * row;
        const uint8_t *s = px + (size_t)y * stride;
        *o++ = 0; /* filter: none */
        for (uint32_t x = 0; x < w; x++, s += 4) { /* B G R X in memory (XR24/AR24) -> R G B */
            *o++ = s[2];
            *o++ = s[1];
            *o++ = s[0];
        }
    }
    /* zlib stream of stored blocks */
    size_t nblocks = (raw_len + 65534) / 65535;
    size_t z_len = 2 + raw_len + nblocks * 5 + 4;
    uint8_t *z = malloc(z_len);
    if (!z) { free(raw); return -1; }
    size_t zi = 0;
    z[zi++] = 0x78;
    z[zi++] = 0x01;
    uint32_t a = 1, b = 0;
    for (size_t off = 0; off < raw_len; off += 65535) {
        size_t n = raw_len - off < 65535 ? raw_len - off : 65535;
        z[zi++] = off + n >= raw_len;
        z[zi++] = (uint8_t)n;
        z[zi++] = (uint8_t)(n >> 8);
        z[zi++] = (uint8_t)~n;
        z[zi++] = (uint8_t)(~n >> 8);
        memcpy(z + zi, raw + off, n);
        for (size_t i = 0; i < n; i++) { a = (a + raw[off + i]) % 65521; b = (b + a) % 65521; }
        zi += n;
    }
    uint32_t ad = (b << 16) | a;
    z[zi++] = (uint8_t)(ad >> 24); z[zi++] = (uint8_t)(ad >> 16); z[zi++] = (uint8_t)(ad >> 8); z[zi++] = (uint8_t)ad;
    FILE *f = fopen(path, "wb");
    if (!f) { free(raw); free(z); return -1; }
    static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};
    fwrite(sig, 1, 8, f);
    uint8_t ihdr[13] = {(uint8_t)(w >> 24), (uint8_t)(w >> 16), (uint8_t)(w >> 8), (uint8_t)w,
                        (uint8_t)(h >> 24), (uint8_t)(h >> 16), (uint8_t)(h >> 8), (uint8_t)h, 8, 2, 0, 0, 0};
    chunk(f, "IHDR", ihdr, 13);
    chunk(f, "IDAT", z, (uint32_t)zi);
    chunk(f, "IEND", NULL, 0);
    fclose(f);
    free(raw);
    free(z);
    return 0;
}
