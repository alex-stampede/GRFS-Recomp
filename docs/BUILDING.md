# Building and developer setup

## What can be built today

| Goal | Public workflow |
| --- | --- |
| Run host tests without the game or SDK | `python3 scripts/check_contributor.py` on macOS with Xcode command-line tools and Python 3 |
| Rebuild the launcher and package it with the 3.1.1 runtime | Partly supported below; the runtime is reused, not rebuilt, and the online components need extra steps |
| Inspect and modify the native Metal backend | Source overlay attached to each native Metal release |
| Inspect and modify SDK graphics patches | Public patches and corresponding release source archives are available |
| Recreate the exact complete game/runtime from an ISO | Not yet a verified clean-checkout workflow; see the open reproducibility task |

Do not interpret a successful launcher build as a successful recompilation of the game. Published binaries currently require Apple Silicon and macOS 27.2 or later. The host-only CI suite uses macOS 15; this does not establish gameplay compatibility with macOS 15.

## 1. Host tooling and tests

Install Xcode command-line tools if needed (`xcode-select --install`) and Python 3. Clone your fork, then run from its root:

```sh
python3 scripts/check_contributor.py
```

The script builds the public Swift host sources and runs synthetic ISO extraction, update signature/replacement, restart-token and output-size tests. It uses a temporary directory, does not launch the game and does not access your real save directory. No private signing key, SDK checkout, ISO or game assets are needed.

## 2. Rebuild the launcher with a release runtime

Use the [v3.1.1 reference app](https://github.com/alex-stampede/GRFS-Recomp/releases/tag/v3.1.1), the recompiled TU3 game app, the verified title update files, and their corresponding ReXGlue SDK. See the [TU3 build notes](../tu3/README.md) for the input inventory.

```sh
export GRFS_STABLE_APP="/absolute/path/to/GRFS Recompiled.app"
export GRFS_TU3_GAME_APP="/absolute/path/to/TU3 game.app"
export GRFS_TU3_ASSETS="/absolute/path/to/extracted TU3"
export GRFS_SDK_DIR="/absolute/path/to/rexglue-sdk"
export GRFS_OUTPUT_DIR="$PWD/.build/dev"
python3 launcher/build.py
```

Use a fresh output directory. The build produces an ad-hoc signed app, a ZIP, and an unsigned updater payload. It retains the renderer and updater from the reference app. No production key is needed.

This does not reproduce the current release:

- **Renderer:** the 3.1.1 Metal library predates MetalFX, FXAA, shader preparation, the 20-buffer pool and the separate presentation queue.
- **Online play:** the script does not build or copy `libLANProbe.dylib`, `libGRFSOnlineMenu.dylib` or `grfs-room`, and 3.1.1 does not include them. The current launcher preloads both libraries, and macOS refuses to start a process when a preloaded library is missing. Put both libraries in `Game.app/Contents/MacOS` and `grfs-room` in the launcher's `Contents/Resources`, then sign the app again before launching the game. `online/native/compile.py` builds `libLANProbe.dylib` once you set the SDK path inside it; the [relay notes](../online/README.md) cover `grfs-room`. There is no public build step yet for `libGRFSOnlineMenu.dylib`, whose sources are the Swift files in `online/native`.

Opening a development app uses the same `~/Library/Application Support/GRFS Recompiled/` data as the normal launcher. Back up `UserData/` before gameplay testing, keep other GRFS instances closed, and retain your working release. The published launcher can offer official updates; decline those while inspecting a local candidate. Host-only tests avoid this shared-data path entirely.

## 3. Work on the SDK or generated game

For the current renderer, start with the native Metal overlay. The 0.10.x archives cover the SDK baseline and the legacy Vulkan backend. The `SDK-SOURCE.txt` attached to 0.10.0.12 and 0.10.0.13 explains how they fit together.

- [4.1.6 native Metal and TU3 source overlay](https://github.com/alex-stampede/GRFS-Recomp/releases/download/v4.1.6/GRFS-Native-Metal-4.1.6-TU3-source.tar.gz)
- [Original development SDK snapshot](https://github.com/alex-stampede/GRFS-Recomp/releases/download/v0.10.0.1/ReXGlue-SDK-source.tar.gz)
- [v0.10.0.12 sources and patches](https://github.com/alex-stampede/GRFS-Recomp/releases/download/v0.10.0.12/GRFS-v0.10.0.12-source-patches.tar.gz)
- [v0.10.0.13 sources and patches](https://github.com/alex-stampede/GRFS-Recomp/releases/download/v0.10.0.13/GRFS-v0.10.0.13-source-patches.tar.gz), the last Vulkan release
- [Public patch map](ARCHITECTURE.md)
- [Game host integration notes](../game-src/README.md)

Use the matching source archive rather than treating upstream `main` as the release baseline. Some patches are incremental against earlier development states; they are not a universally applicable ordered series. `macos-metal-shader-preparation.patch` is already applied in the 4.1.6 overlay. For v12, the catalog-prewarm implementation replaces the earlier pipeline-preload-bypass implementation. Do not apply both blindly. Preserve helper headers such as `ClearPairGuard.h` and `PresentLimit.h` beside their consuming SDK sources. Archives include corresponding modified source where the patch alone is insufficient.

Still needed for a verified full build: a portable project/bootstrap configuration (the overlay's `build_plugin.py` still uses paths from the original development machine), complete code-generation inputs and overrides, pinned dependency/toolchain information, a checked patch application sequence, and a clean build that produces both game modules with the host hooks. These steps must be validated against a contributor-owned compatible ISO. Generated game implementations and original assets must remain local. We welcome PRs that remove these build barriers; do not fill missing steps with guessed commands.
