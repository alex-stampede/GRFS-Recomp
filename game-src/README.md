# GRFS PC options and online menu hooks

This directory contains the host-side UI compiled into the game executable: the **PC Settings** panel, the hooks that show the online room controls, and the keyboard and mouse presets. It does not contain a game executable, assets, or the generated PowerPC implementation.

| File | Responsibility |
| --- | --- |
| `grfs_app.h` | App class: preferences path, dialogs, F5/F6/F8 bindings, PC preset, language commands, save and restart |
| `grfs_pc_options.h` | PC Settings panel, its preferences, and the screen notifications from the game |
| `grfs_online_menu.h` | Room buttons for Multiplayer, Campaign and Guerrilla; calls `libGRFSOnlineMenu.dylib` |
| `grfs_menu_style.h` | Shared colors and buttons |
| `grfs_frame_counter.h` | Forwards `VdSwap` to the runtime and notifies the title library of each guest swap |
| `grfs_output_size.h` | Output size calculation used by the runtime's resolution limit patch |
| `test_output_size.cpp` | Runs in `scripts/check_contributor.py` |
| `test_options_state.cpp` | Checks the screen notifications; needs the ReXGlue SDK, so the host checks do not run it |

## PC Settings

The panel opens from **Extras → Options** with the **PC Settings** button or F5, only while that screen is open. It is a host overlay tied to the original screen; it does not rewrite the game's menu assets. The original audio and subtitle options stay accessible.

- **Language:** English, Spanish or French menus, applied after a restart.
- **Display:** fullscreen or windowed, window size, output resolution limit, MetalFX Spatial and FXAA. **Save and restart** applies size changes.
- **Diagnostics:** Apple's Metal HUD and optional frame metrics in `game.log`.
- **Controls:** mouse camera and sensitivity, editable bindings, **Apply PC preset** and **Restore keyboard defaults**.

Preferences are saved in `UserData/grfs.toml`, outside the signed application. The panel reads Arial from macOS rather than bundling a third-party font.

F4, F5 and F6 cannot be assigned to a control. F6 captures or releases the mouse during gameplay. F8 shows or hides the Campaign and Guerrilla room controls.

## Build integration

1. Generate the game code, then apply the screen hook. For TU3, run `python3 tu3/apply-options.py path/to/generated/aiclass`. For the base game, apply `patches/grfs-native-options.patch` at the game project root. Regenerating the code removes the hook, so apply it again each time.
2. Copy the headers in this directory into the game's `src/` directory. For TU3, use `online/native/grfs_main.cpp` as the entry point. It includes the generated configuration before `grfs_app.h`, and closes the room controls when a match loads.
3. Apply `patches/xgetlanguage-user-preference.patch` and `patches/macos-output-resolution.patch` at the SDK root and rebuild the runtime.
4. Build `grfs` and the AICLASS module with the existing ImGui include path. Package them with the matching runtime and Metal library as described in [BUILDING.md](../docs/BUILDING.md).

The game reports each native screen name through a host command. `Options.feu` shows the PC Settings button; `Multiplayer.feu`, `Campaign.feu` and `HoldTheLine.feu` (Guerrilla) show the matching room controls. Event callbacks only publish atomic state, and all UI work stays on the UI thread. Game input is paused while the PC panel is open.

Dialogs are registered with ImGui only while their screen is open. An empty registered dialog would force continuous host redraws. Shutdown invalidates queued tasks before the dialogs are deleted.

**Save and restart** writes a one-use request supplied by the launcher, then closes the game window. The launcher starts the game again only for a matching request and exit status zero.

## Metal HUD

**Enable Metal HUD** turns Apple's overlay on or off for the active game surface. It shows presentation statistics, which can include repeated images. The separate guest-rate overlay from 0.10.0.7 was removed in 2.1.2.

The HUD code is part of the title library, not the game executable. The version in current releases is `launcher/PerformanceHUD.mm` in the native Metal source overlay. The copy in this repository is the older 0.10.x version.

## Limitations

- Mouse look emulates the right stick and keeps the game's turn-speed limit.
- Key capture supports letters, digits, function keys, common navigation keys, mouse buttons and modifier chords, but not a modifier key by itself.
- In-game prompts still use Xbox button names.
