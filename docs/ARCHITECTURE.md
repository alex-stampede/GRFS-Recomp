# Architecture and patch map

GRFS-Recomp executes statically translated Xbox 360 PowerPC game code on ARM64 through ReXGlue. Guest GPU work runs on a native Metal backend ported from XeniOS: Xenos shaders are translated to SPIR-V, then to Metal Shading Language through SPIRV-Cross. The launcher is native AppKit. The Steam/PC executable is not used.

Releases up to 0.10.0.13 used a different backend, Vulkan through MoltenVK. Most files in `patches/` belong to that backend; the patch map below marks which ones.

| Layer | Source entry points | Responsibility |
| --- | --- | --- |
| Installer / launcher | `launcher/Launcher.swift`, `main.swift`, `LauncherTheme.swift` | Local ISO validation/extraction, launch arguments, cache paths, UI |
| Title update, DLC and storage | `launcher/TitleUpdate.swift`, `DLCInstallation.swift`, `InstallationStorage.swift`; `tu3/install-dlc.cpp` | TU3 preparation in `Game/`, DLC verification and import, installation lock and folder migration |
| Updates / restart | `launcher/Updater.swift`, `UpdateHelper.swift`, `UpdateStorage.swift`, `LegacyBackups.swift`, `RestartRequest.swift` | Signed download verification, app replacement, staging cleanup, explicit restart tokens |
| TU3 code generation and packaging | `tu3/grfs_manifest.toml`, `apply-guard.py`, `apply-options.py`, `launcher/package-stable.sh` | TU3 entry points, hooks applied to the generated code, app packaging. See the [TU3 notes](../tu3/README.md) |
| Host game integration | `game-src/grfs_app.h`, `grfs_pc_options.h`, `grfs_online_menu.h`, `grfs_menu_style.h`, `grfs_frame_counter.h`, `grfs_output_size.h` | F5 options, keyboard/mouse, preferences, online menu hooks, guest swap measurement |
| Online rooms | `online/native/`, `online/relay/` | In-game room controls, System Link network shim, relay and room directory. See the [relay notes](../online/README.md) |
| Presentation adapters | `launcher/GameTitle.m`, `FullscreenDiagnostics.m`, `PerformanceHUD.mm`, `ShaderPreparation.swift` | macOS title/icon/fullscreen integration, HUD and preparation panel. Current releases use the `PerformanceHUD.mm` from the source overlay |
| ReXGlue runtime | Release SDK source archives and `patches/` | Kernel/filesystem/input shims, SDL window and presentation |
| Native Metal backend | Source overlay attached to each native Metal release: `src/rex/graphics/metal/`, `src/rex/ui/metal/` | Command processing, shader translation and caches, textures, EDRAM render targets, presenter, MetalFX and FXAA |
| Game implementation | Generated locally; excluded from Git | Translated default image and AICLASS module, derived from the user's game |

## Native Metal backend

The backend source is not in this Git tree. Each native Metal release attaches it as a source overlay; for 4.1.6 that is [GRFS-Native-Metal-4.1.6-TU3-source.tar.gz](https://github.com/alex-stampede/GRFS-Recomp/releases/download/v4.1.6/GRFS-Native-Metal-4.1.6-TU3-source.tar.gz). Its `upstream.json` records the XeniOS commit it was ported from, and `sdk-overrides/` holds the matching ReXGlue command processor. `build_plugin.py` builds `librexgpu-metal.dylib`, but it still contains paths from the original development machine.

The launcher selects this backend with `--gpu_plugin=metal`. Defaults in 4.1.6:

| Setting | Effect |
| --- | --- |
| `--grfs_present_limit=0`, `--vsync=false` | No host presentation cap and no emulated VBlank wait. Simulation timing has not been validated in every mode |
| `--async_shader_compilation=false` | Shaders and pipelines compile when first needed, which can pause gameplay |
| `--execute_unclipped_draw_vs_on_cpu=true` | Estimates draw extents on the CPU to avoid oversized EDRAM transfers. It is not a software renderer |
| `--grfs_frame_metrics=true` | Logs new game frames, host presentations and the longest frame gap |
| `GRFS_METAL_UNIFORM_PAGES=64` | Pages per uniform buffer. The pool grows to 20 buffers under load |
| `GRFS_PREPARE_CACHED_MSL=1` | Set only by **Prepare Shaders and Play**. Compiles the shader variants already cached on this Mac before gameplay |

The launcher also still sets `GRFS_FORWARD_FLOW`, `GRFS_CLEAR_PAIR`, `GRFS_SPIRV_OPTIMIZE` and `GRFS_SKIP_PIPELINE_PRELOAD`. Those switches belong to the Vulkan patches below, and the 4.1.6 Metal library does not read them.

## Patch map

This is a navigation map, not an automatically applicable patch series. Consult the release source archive and [BUILDING.md](BUILDING.md) before rebuilding.

| Patch / helper | Applies to | Area and behavior |
| --- | --- | --- |
| `macos-metal-shader-preparation.patch` | Metal | Optional preparation of cached shaders, the 20-buffer uniform pool and a separate presentation queue. Already applied in the 4.1.6 source overlay |
| `macos-output-resolution.patch` | Runtime | Presentation output cap; not internal Xenos render-target scaling |
| `macos-presentation-limit-*.patch`, `PresentLimit.h` | Runtime | Host presentation pacing, off by default in 4.1.6; does not unlock game logic |
| `xgetlanguage-user-preference.patch` | Runtime | Runtime language selection |
| `grfs-native-options.patch` | Generated game code | Options screen hook for the base game. TU3 builds use `tu3/apply-options.py` instead |
| `macos-texture-exp-adjust.patch` | SPIR-V translator | Corrects texture result exponent decoding in fetch translation |
| `macos-three-shader-flow.patch` | SPIR-V translator, 0.10.x builds | Simplifies control flow for three exact pixel-shader hash/modification pairs; not a global material replacement |
| `macos-spirv-optimizer.patch` | Vulkan | Runs SPIRV-Tools optimization with structural validation and original-module fallback; validation does not prove visual equivalence |
| `macos-independent-clear-pair.patch`, `ClearPairGuard.h` | Vulkan | Groups eligible independent depth/color clears while retaining fallback and dependency checks |
| `macos-vulkan-persistent-cache.patch` | Vulkan | Persistent shader/pipeline storage handling |
| `macos-pipeline-preload-bypass.patch` | Vulkan | Earlier on-demand pipeline route; superseded by the catalog implementation for v12 |
| `macos-catalog-prewarm.patch` | Vulkan | v12 local catalog merge, startup preparation and compatible private driver cache; disabled in 0.10.0.13 |
| `v0.10.0.13-sync-readback-pool.patch` | Vulkan | Reuses one staging buffer for synchronous shader memory readback instead of allocating one each time |
| `macos-metal-swapchain.patch` | Vulkan | Swapchain replacement ordering for native fullscreen under MoltenVK, despite the name |
| `macos-eager-drawable.patch` | Vulkan | Experimental presentation path; enabled only in 0.10.0.9 and off since 0.10.0.10 |

The 0.10.x builds also forced the base mip level (Mip0) to avoid observed texture seams. Native Metal has used normal mipmap sampling since 2.1.3, and the launcher clears the Mip0 switches before starting the game.

## Data and measurement boundaries

Persistent user data lives outside the app at `~/Library/Application Support/GRFS Recompiled/`:

| Folder | Contents |
| --- | --- |
| `Game/` | Extracted disc files with the TU3 patch files beside them. Versions 3.1.3 to 4.1.4 kept a second copy in `Game-TU3/` |
| `UserData/` | Saves and settings. DLC is installed under `0000000000000000/55530833/00000002/` |
| `CacheTU3/` | Current shader cache, in `shaders/metal/local/<GPU>/55530833/` |
| `Logs/` | Session and preparation logs |
| `Diagnostics/` | Captures and test caches |
| `Updates/`, `Backups/` | Staged downloads and one previous app |

Older releases used other cache folders: v11 used `CacheCombinedFlowV1` and v12 used `Diagnostics/CacheCatalogV1`. Preserve them when comparing versions.

The Metal cache holds translated shader source (`msl_source/`) and compiled Metal libraries (`metallib/`). XSH and XPSO files hold guest shader programs and pipeline descriptions. Native driver caches depend on the hardware and driver. Neither a shader inventory nor a completed preparation progress bar proves that every pipeline needed by every mission is prepared. Do not distribute these game-derived caches in contribution reports.

Metal HUD reports host presentations and GPU timing. With frame metrics enabled, `game.log` reports new game frames separately from presentations. Repeated presentation of an old image can produce a high Metal FPS reading during a game stall, so name the counter you used. See [TESTING.md](TESTING.md).
