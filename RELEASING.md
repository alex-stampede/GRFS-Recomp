# Publishing a release

1. Test changes while preserving the previous playable baseline. Update `version`, `build` (a strictly increasing integer), `tag`, and the actual minimum macOS version in `launcher/version.json`.
2. Set the four packaging inputs described in [the TU3 build notes](tu3/README.md), then run `python3 launcher/build.py`.
3. Compile `launcher/release-tools/SignUpdate.swift`. Keep the private maintenance key **outside the repository**, with permissions `600`. Do not regenerate it for each release: installed apps pin the existing public key. Keep a secure backup outside GitHub.
4. For a new project only, initialize a key with `SignUpdate init /private/path/update.key launcher/update-public-key.txt`. This distribution already has a pinned public key: use its existing private key.
5. Update `README.md` on the default branch with the release version, user-facing changes, and current known issues. Include this update with every release.
6. Sign the manifest with `SignUpdate sign /private/path/update.key launcher/dist/update-payload.json launcher/dist/update.json`.
7. Create a public Release with a tag matching `version.json`. Attach `GRFS-Recompiled-macOS-arm64.zip`, `SHA256SUMS.txt`, `update.json`, and the matching native Metal source overlay with its licenses. The packaging script does not write `SHA256SUMS.txt`; create it with `shasum -a 256`. Publish only after all assets finish uploading.
8. Verify the public download, signed manifest, and upgrade from the previous version. Drafts and prereleases are not selected by the updater's `releases/latest` endpoint.

Never publish `.release-secrets`, private keys, tokens, ISOs, original XEX files, saves, DLC packages, or extracted base-game data. The standard TU3 bundle includes only the title update inventory verified by `tu3/update-assets.sha256`. Compiled archives belong in Releases, not source history.

The replacement helper restores the old app if moving the staged replacement fails. If the new app launches but has a functional regression, close the game and recover `~/Library/Application Support/GRFS Recompiled/Backups/Previous.app.backup` by copying it to Applications with an `.app` extension. Only one previous version is kept outside Applications; redundant legacy backup apps are moved to recoverable Trash. The helper does not automatically detect gameplay regressions.

Documentation-only updates do not require rebuilding or resigning the current Release assets.
