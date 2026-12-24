# Native Metal backend

The native Metal backend runs Xbox 360 (Xenos) GPU work directly on Metal. It was adapted from [XeniOS](https://github.com/xenios-jp/XeniOS) commit `5290a3d5538d0121fcf0951a1a50d079ab2f9796`. It first shipped in 2.1.0 as a manual prerelease and has been the renderer in every release since. The last Vulkan/MoltenVK release is 0.10.0.13.

- [Architecture and patch map](ARCHITECTURE.md): launch defaults, source layout and cache folders
- [Development status](DEVELOPMENT_STATUS.md): known problems and open checks
- [Changelog](../CHANGELOG.md): changes in each release

## What changed after 2.1.0

| Area | 2.1.0 | 4.1.6 |
| --- | --- | --- |
| Minimum macOS | 27.0 | 27.2, since 2.1.6 |
| Distribution | Manual prerelease download | Signed launcher updates, since 2.1.1 |
| Shader cache | Separate empty cache for each launch | Reused from `CacheTU3/`, since 3.1.3 |
| Shader preparation | None | Optional, for variants already cached on this Mac |
| Uniform buffers | 64 pages per buffer, up to 12 buffers | 64 pages per buffer, up to 20 buffers |
| MetalFX Spatial and FXAA | Not available | Optional in F5, since 3.1.6 |

New shaders and pipelines can still pause gameplay when first used.

## Source

Each native Metal release attaches its backend source as an overlay. The [4.1.6 overlay](https://github.com/alex-stampede/GRFS-Recomp/releases/download/v4.1.6/GRFS-Native-Metal-4.1.6-TU3-source.tar.gz) contains the port, helper shaders, launcher sources and third-party licenses. Its build script still uses paths from the original development machine, so it is not a standalone clean build. See [BUILDING.md](BUILDING.md).

## 2.1.0 measurements

These describe the [first release](https://github.com/alex-stampede/GRFS-Recomp/releases/tag/v2.1.0-metal), not the current one. Going from 8 to 64 constant-buffer pages reduced forced command submissions while keeping GPU completion fences. In a same-scene M4 Pro comparison:

| Measurement | Before | After |
| --- | --- | --- |
| Guest submissions per second | 23.66 | 29.97 |
| Mean interval | 42.26 ms | 33.36 ms |
| p95 interval | 53.63 ms | 34.60 ms |

These are guest submission measurements, not independently measured displayed FPS. Campaign gameplay was confirmed with no observed visual defects in that test.
