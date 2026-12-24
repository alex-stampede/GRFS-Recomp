# Launcher development

Native AppKit installer, DLC importer, game launcher and signed updater. See the root [README](../README.md) for player instructions and [RELEASING.md](../RELEASING.md) for release maintenance.

| File | Responsibility |
| :--- | :--- |
| `main.swift` | App entry point and ISO inspection/extraction CLI |
| `Launcher.swift` | ISO selection, validation, progress, game launch, persistent data |
| `TitleUpdate.swift` | Adds the verified TU3 patch files to `Game/` and merges an older `Game-TU3/` |
| `DLCInstallation.swift` | Local DLC verification, installation progress, and atomic import |
| `InstallationStorage.swift` | Installation lock, verified folder migration and recovery after an interruption |
| `Updater.swift` | GitHub Release lookup, user consent, Ed25519 verification, staged download |
| `UpdateHelper.swift` | App replacement, previous-version backup, and relaunch |
| `UpdateStorage.swift` | Finds and removes the updater's own staging folders |
| `LegacyBackups.swift` | Moves backup apps left by early launchers out of Applications |
| `RestartRequest.swift` | One-use restart requests from F5, and the saved fullscreen preference |
| `ShaderPreparation.swift` | Progress panel for **Prepare Shaders and Play** |
| `ExperimentalGraphics.swift` | Developer window from the Vulkan-to-Metal transition; not used for normal play |
| `LauncherTheme.swift` | GRFS artwork, dark AppKit theme, progress and action button |
| `Resources/Background.jpg` | User-provided launcher background; game artwork retains its owners' rights |
| `GameTitle.m`, `FullscreenDiagnostics.m` | Window title, Dock icon and optional fullscreen trace, loaded into the game as `libGRFSWindowTitle.dylib` |
| `PerformanceHUD.mm` | 0.10.x HUD. Current releases use the version in the native Metal source overlay |
| `compatible-game.json` | Compatible executable hashes; no executable content |
| `required-files.json` | Expected file names and sizes |
| `version.json` | Release version, build number, tag and minimum macOS version |
| `build.py` | Checks the four input paths and runs `tu3/launcher/package-stable.sh`: packaging, ad-hoc signing, ZIP and unsigned update payload |

## Verification

For the complete game-free host suite, run `python3 scripts/check_contributor.py` from the repository root. It compiles all current Swift sources and runs tests in temporary directories. See [developer setup](../docs/BUILDING.md) and [validation requirements](../docs/TESTING.md). For packaging the current launcher, use the [TU3 build notes](../tu3/README.md).

Tests cover extraction, malformed images, TU3 folder migration, restart requests, signature validation, tampering, incorrect keys, allowed download origin, build comparisons, app replacement, previous-version backup, and preservation of external save data. The published Release's lookup, manifest verification, download checksum, app identity/build, and code signature have also been exercised through the updater against GitHub.

The private signing key is not included. A build signed with another key will be rejected by apps that pin this project's current public key.

## Application identity

The packaged game lives in `Contents/Resources/Game.app`, with bundle identifier `local.grfs.game`. Its executable and runtime libraries remain together in `Game.app/Contents/MacOS`, preserving executable-relative library loading. Both the launcher and nested game bundle use the same `GRFS.icns`.

`test_package.py` checks both bundle identities, matching icons, Foundation main-bundle resolution, code signatures, and unchanged runtime code sections. Set `GRFS_RUNTIME_DIR` to the tested baseline before running it. It also requires the bundled MoltenVK library, so it can pass for a package based on the 3.1.1 app but stops with `Missing packaged Vulkan driver manifest` on the published 4.1.6 app, which no longer includes MoltenVK. The actual public upgrade from v0.10.0.1 to v0.10.0.2 was also applied through the installed launcher and relaunched the game on the development Mac.

## TU3 storage

The launcher locates an existing profile through its `installation.json`. Use
**Open Existing Installation…** from the app menu to register a profile in a
custom folder. Choose the desired profile if the launcher discovers several.

The launcher uses one `Game` directory. Fresh installations place the XEXP
patch files next to the original XEX files. The runtime applies the patches
when loading the game.

For a prior two-directory installation, the launcher checks the common files
and keeps content unique to either tree. When the old `Game-TU3` already has
everything needed, the launcher activates it with a directory swap. If both
trees have unique files, it first builds and verifies a combined tree.
Conflicts are reported before activation. A journal lets the next launch
finish cleanup after an interruption without deleting the active game.

## Launcher scratch space

The downloader removes the ZIP after verifying the extracted app. Once the
replacement succeeds, the helper removes that transaction's staging directory.
On startup the launcher also removes recognized stages at least one day old
whose build is at or below the installed build.

Use **Move Diagnostics to Trash…** from the app menu to clear recorded captures
and diagnostic caches for the selected profile. Normal play does not create a
shader preparation progress file. A preparation progress file goes in its
session log directory and is removed when the game exits.

## Legacy packaging (0.10.x, Vulkan)

These notes apply only to the Vulkan/MoltenVK releases. `GRFS_RUNTIME_DIR`, `GRFS_GPU_FILE` and the icon and title-library steps belong to the [0.10.0.13 version of `build.py`](https://github.com/alex-stampede/GRFS-Recomp/blob/v0.10.0.13/launcher/build.py). The current script keeps the title library, icon and Metal library from the reference app.

### Fullscreen patch

`../patches/macos-metal-swapchain.patch` changes only macOS swapchain replacement ordering in the SDK presenter: destroy the previous swapchain before constructing its replacement, avoiding MoltenVK resetting the replacement’s CAMetalLayer to 1×1 while completing older presents. The compiled Vulkan runtime must include this patch. The owner confirmed visible fullscreen and windowed output in the instrumented test.

The package test also checks that the bundled Vulkan ICD manifest exists and resolves to the bundled MoltenVK library.

### v0.10.0.6 packaging

The release GPU includes `patches/macos-vulkan-persistent-cache.patch` against
the previously distributed SDK sources. Build a compatible SDK with that patch,
then set `GRFS_GPU_FILE` to its `librexgpu-xenos.dylib` when using a preserved
`GRFS_RUNTIME_DIR`. `build.py` generates the transparent ICNS from DockIcon.png.
`GRFS_OUTPUT_DIR` optionally selects a separate packaging directory. The release
uses synchronous shaders and a rollback-safe CachePersistent directory.

### v0.10.0.7 packaging

Compile the game with all three `game-src` headers. The new macOS VdSwap wrapper
must be in the executable; the SDK runtime/GPU remain the protected v0.10.0.6
versions. `build.py` compiles the title shim and `PerformanceHUD.mm` as Objective-C++.
Keep its exported HUD bridge symbols; the game resolves them at runtime. The HUD
is disabled by default, opt-in in F5, and persists via `UserData/grfs.toml`.

### v0.10.0.10 packaging

Apply macos-texture-exp-adjust.patch and macos-pipeline-preload-bypass.patch in addition to the retained v9 optimizer patch. Pass the resulting GPU via GRFS_GPU_FILE and preserve the other v9 runtime files. Launcher enables execute_unclipped_draw_vs_on_cpu, disables eager drawable acquisition, and bypasses stored pipeline preload. CacheTextureExponentV1 is separate from old caches; no legacy shader/pipeline import occurs. Saves and installed Game are unchanged. Owner checks are recorded in [validation-v0.10.0.10.md](../docs/validation-v0.10.0.10.md); the owner accepted the final package on M3 and approved publication.

### v0.10.0.11 packaging

Apply macos-three-shader-flow.patch and macos-independent-clear-pair.patch after the retained v10 patches; copy patches/ClearPairGuard.h alongside render_target_cache.cpp. The explicit dynamic-rendering helper adds a method but no class fields. Rebuild both command_processor.cpp and render_target_cache.cpp. Package the tested GPU library with GRFS_GPU_FILE. Launcher enables GRFS_FORWARD_FLOW=1 and GRFS_CLEAR_PAIR=1 with separate CacheCombinedFlowV1. Original fallback, saves and installer remain. See [validation-combined-flow-20261028.md](../docs/validation-combined-flow-20261028.md).
