#pragma once
#include <stdint.h>

/* Board geometry. The defaults are the OnePlus 6T (fajita); build.sh overrides
 * them from tools/<board>.env (e.g. tools/dipper.env for the Mi 8, whose panel
 * is 1080x2248). Both boards use the same splash framebuffer address. */
#ifndef FB_BASE
#define FB_BASE		0x9d400000UL	/* cont_splash_region (36 MiB) */
#endif
#ifndef FB_W
#define FB_W		1080
#endif
#ifndef FB_H
#define FB_H		2340
#endif
#ifndef FB_STRIDE
#define FB_STRIDE	(FB_W * 4)	/* a8r8g8b8, matches mainline simplefb */
#endif

#define RED	0xffff0000U
#define BLUE	0xff0000a0U
#define WHITE	0xffffffffU
#define YELLOW	0xffffff00U
#define GREEN	0xff00ff00U

extern volatile uint32_t *con_fb;

void con_clear(uint32_t bg);
void con_skip(void);
void con_str(const char *label, const char *s);
void con_hex(const char *label, uint64_t v);
/* label, then "a=xxxxxxxx b=xxxxxxxx" style pairs of 32-bit values */
void con_hex2(const char *label, const char *a, uint32_t va, const char *b, uint32_t vb);
