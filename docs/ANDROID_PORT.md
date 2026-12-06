# Android / Linux port of WindowsiOS — status

Stage 1 (done): `core/` + `host/jit_region` + `host/enter.S` build and pass the unit tests on Linux arm64.

* `host/hv_plat.h` — the only place that knows the OS: counter (`cntvct_el0` / `cntfrq_el0` instead of
  `mach_absolute_time`, guest CNTFRQ follows the host's), timed condvar wait, thread CPU time.
* `host/jit_region.c` — Linux: one `memfd`, mapped RX (runs) and RW (written). Never W+X.
* `core/translate.c` — guest counter reads are a plain `mrs cntvct_el0` (no macOS commpage).
* `host/enter.S`, `tests/*.S` — symbol prefix and `adrp` syntax via `SYM()/ADRP()/LO12()`.
* `Makefile.linux` — native, cross (clang + qemu-user) and NDK builds. `.github/workflows/core-arm64.yml`.

## Known risks to check on the phone
1. SP holds the *guest's* SP while translated code runs. Any signal delivered without `SA_ONSTACK` on a
   `sigaltstack` would push its frame onto a guest address. Bionic/ART/debuggerd handlers must be checked;
   the VM thread should block all signals it does not own (`pthread_sigmask`) and own its handlers.
2. SELinux/Knox must allow executing the memfd mapping (ART's JIT does the same; `test_jit_region` proves it).
3. Host x18 is reserved by Bionic (shadow call stack) — the translator already never uses it.
4. `DC ZVA` fast path needs a 64-byte host block (checked at translation time, falls back otherwise).

## Next stages
2. `devices/`: drop Metal/CoreAudio, add Android surface + AAudio; libslirp via NDK; `host/winvm.c` signal path.
3. UEFI + Windows image on a `windows-11-arm` runner (DISM apply, bcdboot, NetKVM, hive tweaks).
4. APK shell (Kotlin): surface, touch/keyboard → xHCI, files.
5. GPU: see GPU.md.

## Result of the first on-device run (Galaxy S25, SM8750, Android 16, untrusted_app)
classify, jit_region (memfd RX+RW), operands, jit, mmu, exc: PASS. JIT blocks execute, the software MMU and
exceptions work on Oryon. `mem` failed in the "fast path, MMU on" mode only: the tests used `aligned_alloc`
memory as guest physical addresses, and on Android 11+ heap pointers carry a tag in the top byte (TBI).
Rule for the engine: guest RAM, page tables, stacks and device buffers come from `mmap` (untagged), never
from `malloc` (`winvm.c` sigaltstack too). Tests now use `hv_test_alloc` (mmap).

## Stage 2 (this drop): the whole VM builds and boots real UEFI on Linux
`make -f Makefile.linux vm` builds `build/winvm_cli` (headless CLI, same board/devices as the iOS app) with
Linux/Android backends: `devices/fb_png.c` (scanout pointer + PNG screenshot, no Metal), `host/audio_null.c`,
`host/net_stub.c` (use `NET=slirp` for libslirp), `host/main_linux.c`. Apple-only code in `winvm.c`, `winvirt.c`,
`share.c`, `disk.c` is behind `#ifdef __APPLE__` with Linux equivalents.
Verified (qemu-user, Neoverse-V1): EDK2 ArmVirtQemu boots through the JIT, ramfb 800x600 comes up, the guest
finds virtio-net on PCIe and runs the UEFI boot manager (PXE attempts) — see `docs/uefi-boot.png`.
The APK has a "Boot UEFI" button that does the same on the phone and shows the guest screen.
Still to do: Windows image (CI, windows-11-arm runner), libslirp for NDK, live SurfaceView + input in the app,
AAudio backend, then GPU (docs/GPU.md).

## Result of the first UEFI boot on the phone (S25)
EDK2 banner at 153 ms, ramfb at 743 ms, boot manager ("No bootable option", no disk attached) at 6.4 s, clean halt.

## Stage 3: Windows image (CI)
`.github/workflows/windows-image.yml` -> `scripts/winimg/Build-WindowsImage.ps1` on a `windows-11-arm` runner:
catalog -> official ARM64 Pro ESD -> GPT VHD -> native DISM apply -> unattend + offline registry -> NetKVM -> bcdboot
(+ EFI\Boot\bootaa64.efi fallback) -> raw disk streamed through gzip -> parts <= 1.9 GB -> DRAFT release.
