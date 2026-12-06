# GPU plan: virtio-gpu + Venus (Vulkan) for the Windows guest

Guest (all exists, ARM64, test-signed): `viogpu3d` WDDM driver + Mesa UMDs (D3D9/10/11 via "Neptune",
OpenGL via Zink, Vulkan via Venus) — forks `milesbuckton/kvm-guest-drivers-windows`, `milesbuckton/yttrium-virtio-gpu`,
upstream `osy/virtio-win-mesa`. Needs test signing + the public test certificate in the guest.

Host (to write): a `virtio-gpu` PCI device (1af4:1050) in `devices/` with
 - control/cursor queues, 2D resources + scanout (replaces ramfb as the display), then
 - blob resources + host-visible memory window + Venus capset, forwarding command streams to `virglrenderer`
   (built with `-Dvenus=true`) which calls the phone's Vulkan driver (Adreno).
 Because guest RAM is a host mapping in this engine, "guest maps host GPU memory" = map that memory at a
 guest-physical window and add it to the software MMU's RAM table.

Hard part on Android: Venus expects the host driver to export `VK_EXT_external_memory_dma_buf`,
`VK_EXT_image_drm_format_modifier`, `VK_EXT_queue_family_foreign`. Adreno on Android does not expose all of
them as-is. Termux projects patch virglrenderer to go through `AHardwareBuffer` for Adreno
(`ThatMG393/vulkan-virtio-venus-termux`). Fallbacks, in order: Venus+patched virglrenderer -> gfxstream-style
own serializer -> guest WARP (CPU D3D, always works, slow).
