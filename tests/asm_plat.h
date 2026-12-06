#ifndef ASM_PLAT_H
#define ASM_PLAT_H
#ifdef __APPLE__
#define U_ _
#define SYM(x) _##x
#define ADRP(r, s) adrp r, s@PAGE
#define LO12(s) s@PAGEOFF
#else
#define U_
#define SYM(x) x
#define ADRP(r, s) adrp r, s
#define LO12(s) :lo12:s
#endif
#endif
