# TU3 integration for Xbox 360 media 2DF41A75

TU3 has been part of the standard launcher since 3.1.3. The title-specific ReXGlue manifest, `grfs_manifest.toml`, records TU3 entry points and the module registry for Default and AICLASS. After code generation, copy `apply-guard.py` next to the `generated` directory and run it to apply the firing-range guard.

Preparing the code-generation inputs is not public yet. The maintainer's private `prepare-tu3.py` validates an original disc and update package, stages the verified XEXP files beside their XEX files for ReXGlue, and keeps the non-executable files on `update:`. No game files, generated title code, title update files or save data belong in this repository.

## PC settings on TU3

After generating AICLASS, run `python3 tu3/apply-options.py path/to/generated/aiclass`.
The base observer in `sub_884EEA08` moved to `sub_884FA3C0` in TU3. The observer
forwards the screen name after the guest's `ScreenLoaded` comparison and string
length calculation. Rebuild AICLASS before packaging.

## Standard launcher package

Use the verified 3.1.1 app, the recompiled TU3 game app, the extracted update
matching `update-assets.sha256`, and the ReXGlue SDK used by the runtime.

```sh
zsh tu3/launcher/package-stable.sh "$STABLE_APP" "$TU3_GAME_APP" "$TU3_ASSETS" "$REXGLUE_SDK" "$OUTPUT_DIR"
```

The packaging script retains the reference launcher identity, Metal and runtime
binaries, and pinned updater key. It replaces the two recompiled game modules and
bundles the verified TU3 payload. It writes the app, ZIP and unsigned update
manifest. See [release maintenance](../RELEASING.md) for the signing step.

The result keeps the 3.1.1 renderer and does not include the online libraries that
the current launcher needs. See [BUILDING.md](../docs/BUILDING.md) before using it.

At runtime the launcher places the three XEXP files alongside their matching
originals in `Game/`, merging an older `Game-TU3/` folder if there is one, and mounts
the bundled update assets at `update:\`. The DLC installer stages verification and extraction
outside the live content directory and publishes the verified content and its
metadata together.
