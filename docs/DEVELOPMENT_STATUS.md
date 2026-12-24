# Development status — December 2026 (4.1.6)

This page distinguishes published software, historical validation and current reports. It is not a claim that all scenes work correctly.

## Published software

- **Latest published app: 4.1.6** (December 16, 2026, build 2026121601). See its [release](https://github.com/alex-stampede/GRFS-Recomp/releases/tag/v4.1.6), signed update manifest and native Metal source overlay. It requires Apple Silicon and macOS 27.2 or later.
- The renderer has been native Metal since 2.1. The last Vulkan/MoltenVK release is [v0.10.0.13](https://github.com/alex-stampede/GRFS-Recomp/releases/tag/v0.10.0.13).
- Campaign, Gunsmith, Guerrilla and online rooms for PvP and co-op have been playable. Title Update 3 is included, and three DLC packs can be installed from the player's own files. These are observed features, not complete mission, map or DLC coverage.
- Development machine: Mac mini M4 Pro, 24 GB. Additional owner testing: MacBook Air M3, 8 GB.

## Known problems and open checks

- New shaders and pipelines can pause gameplay when first used, and frame pacing can dip in heavier scenes. **Prepare Shaders and Play** covers only the variants already cached on that Mac.
- 4.1.6 removes the default emulated VBlank wait and the presentation cap. One instrumented M4 Pro campaign segment averaged about 58 new game frames per second. A constant 60 FPS, and simulation timing across every mode, have not been validated.
- The black-flash fix from 3.1.1 still needs extended campaign coverage and a retest on M3 Air.
- Intermittent Gunsmith material defects remain. Earlier Gunsmith and loading-screen HUD glitches and shadow flashes are waiting for a targeted retest.
- Online rooms depend on the availability of the preview relay.

## Evidence from the Vulkan builds (0.10.x)

These results predate the native Metal backend. They are owner-reported observations and inspected diagnostic metadata, not an independently reproduced clean-room benchmark. Use them as background, and confirm a problem on the current release before relying on them.

| Observation | What it establishes / does not establish |
| --- | --- |
| Slow M3 scenes become faster in NVG than in normal vision | The rendering workload changes; it does not identify texture bandwidth, a particular shader or CPU/GPU synchronization as the sole cause |
| Corruption reproduced with a fresh empty diagnostic cache, zero stored pipeline preload and private driver-cache reuse disabled | Inherited cache contents and startup prewarm are not necessary to reproduce the issue; repeated cache deletion is not a demonstrated fix |
| Returning to the October 28 combined GPU binary still left incorrect weapon materials | The newer GPU binary alone does not explain all reported corruption; this was not a full runtime rollback |
| A subsequent fresh-cache run disabled general SPIRV-Tools optimization; incorrect accessories and NVG geometry still appeared | Disabling the general optimizer is not sufficient to fix the issue. Three targeted flow simplifications and paired clears were still enabled |
| Mip0 remained active in these reports | The failures cannot be attributed merely to accidentally enabling automatic mip selection |
| No shader-module creation error in the inspected last comparison | Successful module/pipeline creation does not establish correct pixels or vertex data |

v0.10.0.13 then synchronized shader memory writes with CPU readback, and its M3 tester saw no graphical errors in Gunsmith, campaign or Guerrilla. That was one tester's report, not proof of the cause. The root cause of the remaining material defects is **unconfirmed**. Do not assign them to shader caches, the optimizer or mipmaps without new evidence.

## Useful work now

1. Check on 4.1.6 whether the Gunsmith material failures (PP19 accessories or PP2000) and stretched NVG geometry still occur ([issue #2](https://github.com/alex-stampede/GRFS-Recomp/issues/2)). If they do, record the exact release, settings and Mac, then identify the affected draw, texture fetches, shader variant and resource lifetime. Avoid making testers replay early campaign missions unnecessarily.
2. Separate shader translation, texture decoding/binding and resource synchronization with controlled changes. Keep reference imagery and preserve all effects.
3. Make the full ISO-to-runtime build reproducible from public inputs plus the user's own ISO ([issue #1](https://github.com/alex-stampede/GRFS-Recomp/issues/1)).
4. Reduce sustained frame cost and first-use pipeline hitches separately; report honest counters and frame times ([issue #3](https://github.com/alex-stampede/GRFS-Recomp/issues/3)).
5. Check game speed, animation and physics with uncapped frame generation in each mode.
6. Extend DLC coverage to the remaining maps and audio.

Older release-specific validation remains in this directory for provenance. It covers the Vulkan builds and must be read with the later reports above in mind.
