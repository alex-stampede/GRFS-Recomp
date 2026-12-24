# Changelog

## 4.1.6 — December 16, 2026

- Removed the default emulated VBlank wait and host presentation cap, so the game can generate more frames on supported hardware. Uncapped rendering may increase power consumption.
- Retained the native Metal renderer, 20-buffer pool, graphics options, TU3, DLC support and online features.
- Tested in campaign on MacBook Air M3 with 8 GB of memory. One instrumented M4 Pro campaign segment averaged about 58 new game frames per second at 5K output with MetalFX. A constant 60 FPS and simulation timing across every mode have not been validated.

## 4.1.5 — December 9, 2026

- Use a single `Game` directory for Title Update 3. Check both older trees before combining them and finish cleanup safely after an interrupted migration.
- Keep the launcher ready message focused on the game.
- Reclaim old updater staging space, remove downloaded files after an update, and let users move diagnostic captures to Trash.

## 4.1.4 — December 9, 2026

- Use APFS clones for new TU3 preparations, with a normal-copy fallback.
- Optimize existing TU3 installations by cloning verified matches and preserving modified and additional content.
- Resume a verified migration after interruption and reuse the prepared installation on subsequent launches.
- Recognize custom installation folders and offer a choice when multiple profiles are detected.

## 4.1.3 — December 4, 2026

- Redesigned the F5 and online room controls, including the public server browser.
- Moved PC Settings below the Metal HUD and kept the save actions visible in smaller windows.
- Reserved F7 for Achievements and moved the co-op room toggle to F8.

## 4.1.2 — December 2, 2026

- Added direct launch through **Play Game** and optional **Prepare Shaders and Play**.
- Moved Metal presentation to a dedicated queue with synchronization for shared frame textures.
- Tested the separate queue in campaign on MacBook Air M3 with 8 GB of unified memory.

## 4.1.1 — December 1, 2026

- Added online System Link PvP, Campaign co-op and Guerrilla co-op, public room lists and private invitation codes.
- Closed the online room panel when a match begins loading.
- Raised the native Metal uniform-buffer pool limit from 12 to 16. The December 2 update of 4.1.1 raised it to 20.
- Documented the multiplayer flow and the image softness that can result from combining FXAA with MetalFX Spatial.
- The December 2 update also prepared locally cached Metal shader variants before gameplay and set SDL presentation to 120 FPS by default.

## 3.1.6 — November 30, 2026

- Added independent MetalFX Spatial and FXAA options in F5, off by default.
- Added a fullscreen output resolution limit and optional frame metrics in the session log.

## 3.1.5 — November 27, 2026

- Showed the game version and the installation status of the three DLC packs in the launcher.
- Imported only missing packs, and disabled **Install DLC…** when all three are installed.

## 3.1.4 — November 27, 2026

- Restored the **PC Settings [F5]** button and shortcut on TU3.

## 3.1.3 — November 27, 2026

- Included Title Update 3 in the standard launcher and applied it automatically to the compatible disc.
- Added **Install DLC…** with installation progress.

## 3.1.2 preview — November 26, 2026

- Previewed TU3 and DLC as a separate manual download with its own game data, saves and shader cache.

## 3.1.1 — November 26, 2026

- Fixed the black flashes reproduced in campaign by retiring completed texture-cache work before a draw prepares its texture bindings. Longer sessions and an M3 Air retest were pending.

## 2.1.6 — November 25, 2026

- Applied the Xbox 360 constant depth bias in Metal's viewport, fixing the distant-character patches reproduced in Guerrilla on M4 Pro.
- Fixed startup error 9 from the initial 2.1.6 download, and connected the F5 Metal HUD switch to the active game surface.
- Fixed intermittent corruption of the Deploy Sensors HUD panel in the tested checkpoint (HUD hotfix, build 2026112504).
- Raised the minimum system to macOS 27.2.

## 2.1.5 — November 19, 2026

- Restored the F5 display-mode switch, Metal HUD toggle and **Save and restart**, and added window-size presets.

## 2.1.4 — November 19, 2026

- Applied saved fullscreen after attaching the Metal presenter, avoiding a startup slowdown.
- Guarded the missing record implicated in the Gunsmith firing-range freeze.

## 2.1.3 — November 18, 2026

- Switched to normal mipmap sampling and memexport-only mode, with resolve waits disabled.

## 2.1.2 — November 17, 2026

- Used native output and unlimited host presentation, and removed the FPS and output-resolution caps from F5.
- Corrected the Metal HUD switch and removed the separate guest-counter overlay.

## 2.1.1 — November 12, 2026

- Shortened shader preparation pauses by avoiding redundant source scans.
- Protected gamma uploads and presenter frames until the GPU finishes with them.

## 2.1.0 prerelease — November 12, 2026

- Introduced the native Metal backend adapted from XeniOS as a manual download, while 0.10.0.13 stayed on the update channel. See [NATIVE-METAL.md](docs/NATIVE-METAL.md).

## 0.10.0.13 — November 5, 2026

- Synchronized shader memory writes with CPU reads and reused staging buffers instead of allocating them for every operation.
- Disabled startup catalog prewarming and isolated shader caches per launch.
- Removed the launcher quit warning during gameplay.

## 0.10.0.12 — October 30, 2026

- Prepare validated local shader/pipeline catalogs and retain compatible native cache data; keep fresh runtime binding identities.
- Show a GRFS preparation panel over fullscreen Spaces, follow the game display and dismiss on completion or game submission evidence.
- Add F5 host presentation caps, Metal HUD plus guest submission/stall counter, rounded black application icons.
- Preserve v11 rendering fixes, synchronous compilation/submission, ISO installation, updater, controls and persistent saves.
- ISO-wide extraction and complete pipeline coverage remain pending; no guaranteed 30 FPS claim.

## 0.10.0.11 — October 28, 2026

- Simplify control flow in three exact pixel shader variants (C8B7, FBF5 and D204), retaining texture operations, precision and shader interfaces.
- Group compatible independent depth/stencil and color resolve clears with explicit dynamic-rendering attachment views, including guest 10-bit color. Keep the original fallback when transfers, host-depth stores, overlap or unsupported layouts are involved.
- Preserve the original clear rectangle and format conversion; no global rendering-mode or synchronization change.
- Use a separate CacheCombinedFlowV1 namespace; retain earlier caches, saves and installed game data.
- Owner tested the combined build on MacBook Air M3 and reported no visual bugs. Two captures confirmed 777 grouped clears. Guest cadence remained 12.91–13.11 requests/s (76.3–77.5 ms mean) in the tested slow scene; these are not displayed FPS and no controlled uplift or guaranteed 30 FPS is claimed.
- Dynamic-rendering GPU equivalence checks passed 48 rectangle/value cases. No diagnostic F8/F9 selector or GPU stage instrumentation is included in the normal launcher.

## 0.10.0.10 — October 27, 2026

- Correct texture color exponent decoding: use signed bits 13:18 of fetch word 3, independently of LOD bias in word 4.
- Enable unclipped draw extent estimation. M3 extentOn → extentOff → extentOn validation associated disabled estimation with Gunsmith geometry corruption.
- Bypass stored pipeline preload and pipeline-record append; retain Xenos shader storage, SPIR-V optimization and in-process pipeline caching.
- Use a separate CacheTextureExponentV1 namespace, preserving earlier caches and all save data.
- Keep synchronous shader compilation and queue submissions; disable experimental eager drawable acquisition.
- Owner reports smoother M3 play and clean Gunsmith/campaign/Guerrilla in the tested configuration. No controlled frame-rate improvement is claimed; first-use compilation remains.
- Owner validated the final packaged app on M3 and approved publication.

## 0.10.0.9 — October 26, 2026

- Optimize translated SPIR-V before MoltenVK pipeline creation, preserving precision and shader interfaces with validated fallback.
- Prepare optimized variants from known pipeline records at startup; retain persistent shader storage. Unseen shaders can still stall on first use.
- Acquire the Metal drawable outside the shared Vulkan queue lock while retaining synchronous submission.
- Warm M4 Pro comparison:22.26→24.24guestrequests/s,44.92→41.26ms,p9547.68→44.18ms. M3 improvement remains unmeasured.
- Preserve mip0,MSAA,F5,fullscreen/Game Mode,controls,saves and installer.

## 0.10.0.8 — October 23, 2026

- Add an F5 Fullscreen / Windowed selector, applied on restart.
- Add F5 output resolution limits: 720p, 900p, 1080p (default) and Native, retaining native fullscreen and aspect ratio.
- Add Save and restart: persist settings, use the established window-close path, and relaunch through the existing launcher.
- Accept only a matching one-use restart request from a child that exits successfully; normal exits and crashes do not loop.
- Keep mip0, the validated GPU library, synchronous shaders, installer, savedata and persistent cache. This changes presentation dimensions, not Xbox internal rendering.

## 0.10.0.7 — October 22, 2026

- Detach the PC Settings dialog while native Options is closed, avoiding continuous empty UI redraws.
- Add an optional F5 performance HUD with guest swap requests/s, mean interval and p95; save its enabled state with PC preferences.
- Use a native mouse-transparent HUD instead of keeping the ImGui renderer attached during gameplay.
- Disable inherited Apple presentation HUD in normal launches to avoid confusing UI presentations with game requests.
- Keep the v0.10.0.6 GPU/runtime and graphics settings. Owner verified F5, HUD toggling, saving and gameplay; M3 performance uplift is not yet measured.

## 0.10.0.6 — October 21, 2026

- Package the transparent GRFS skull as the application ICNS, matching the running Dock icon.
- Rewind macOS append-update shader and pipeline files before reading their headers, preventing existing storage from being truncated on reopen.
- Import existing shaders into a separate persistent cache; prefer the tested Game Mode cache when present and keep older storage intact for rollback.
- Retain native fullscreen/Game Mode, synchronous compilation, controls and the current graphics settings.
- Add current Campaign, Gunsmith and Guerrilla screenshots. The owner reports smoother revisited sections on MacBook Air M3; these runs do not measure FPS or Celsius temperatures.

## 0.10.0.5 — October 21, 2026

- Apply the transparent GRFS skull directly to the running launcher and game Dock icons.
- Declare macOS Game Mode support and the Games application category for both app bundles.
- Start the game in native macOS fullscreen, where the system can activate Game Mode. A previously disabled per-game preference is respected.
- Preserve the v0.10.0.4 game/runtime/GPU code and graphics configuration. No performance or geometry experiments are included.

## 0.10.0.4 — October 19, 2026

- Added PC Settings in Extras → Options, opened with F5 or a click.
- Added opt-in mouse controls, sensitivity, editable bindings, and middle-click right-stick press.
- Added English, Spanish, and French menu language selection with persistent preferences.
- Preserved the playable baseline and fullscreen fix; original Xbox prompts remain.
- Cinematic and scene-reload graphical artifacts remain unresolved.

## 0.10.0.3 — October 19, 2026

- Redesigned the launcher around the supplied GRFS background, dark colors, and teal accents.
- Translated launcher messages, installer actions, and update dialogs to English.
- Keep one rollback copy outside Applications and migrate legacy backup apps; redundant copies go to recoverable Trash.
- Documented current keyboard mappings, the Mac mini M4 Pro 24 GB development system, and owner-reported successful testing on MacBook Air M3 8 GB.
- Added a packaged Vulkan driver-manifest check and a macOS swapchain recreation fix. The owner confirmed working fullscreen entry and return to windowed mode on the development Mac.

## 0.10.0.2 — October 19, 2026

### Fixed

- Package the game process as a nested macOS application with its own bundle identity and the same icon as the launcher. This replaces the generic black `exec` Dock icon during gameplay.
- Keep runtime libraries beside the game executable so the playable baseline and renderer settings remain unchanged.
- Preserve the existing installation, save data, shader storage, and hidden installer behavior.
- Verified the signed public update from v0.10.0.1 to v0.10.0.2 on the development Mac, including previous-version backup and game relaunch.

## 0.10.0.1 — October 19, 2026

### Added

- Native macOS launcher with local Xbox 360 ISO selection and XDVDFS extraction.
- Installation progress and compatibility checks for game executables and expected file sizes.
- Direct launch after installation, with a hidden installer window during gameplay.
- GitHub Release checks and optional updates using a pinned Ed25519 public key and SHA-256 verification.
- A separate update helper with previous-version backup and app relaunch.
- Persistent game files, save data, logs, and shader storage outside the application bundle.
- Packaging scripts, updater and ISO tests, and third-party license notices.

### Playable baseline

- Campaign creation, gameplay into the second mission, saving, continuation, and Guerrilla observed working on the development Mac.
- Preserves the FBO renderer path, mip0 workaround, and campaign content-enumeration correction.

### Known limitations

- Cinematic flicker and corruption after some scene reloads remain.
- Shader compilation can still cause pauses.
- Apple Silicon and macOS 27.0+ only in the current package; another Mac has not yet been validated.
- Ad-hoc signing only; no Apple notarization.
- Upgrading between two public Releases still needs validation.

## Project page refresh

- English documentation, a custom banner, download badges, feature and compatibility tables, and clearer installation/support instructions.
- Documentation changes do not change the published runtime or require reinstalling the game.
