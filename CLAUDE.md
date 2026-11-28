# Working on cosmocc-build

Use README.md for build and install commands. Use NOTES.md for patch maintenance, CI,
and platform tests. Check the source and host state before relying on old results.

## Git and patches

- Ask the user before creating any commit or pushing to any remote. Wait for approval
  for the specific action. Ask before publishing or uploading artifacts.
- Keep numbered patches in application order. Fold corrections into the change they fix.
  Give each patch a purpose and a test when possible. See NOTES.md for the upstream matrix.
- Compare patched source trees when regrouping patches. Source keys include patch text
  and sidecars. Changes to lib.sh affect all job keys that use it.
- Cosmopolitan changes are commits on the `fork` branch of spaceface777/cosmopolitan,
  pinned by archive in sources.txt. See NOTES.md. The same patch rules apply to them.

## Testing

- Report the exact platform, input, and observed result. Keep long build logs on disk.
- The arm64 Linux build uses the `cosmo-build` container. The checkout is available at
  `/w/cosmocc-build` and the `cosmo-o` volume at `/o`. Create directories on the
  `/w` mount from macOS.
- The original Quercus trees at `/Volumes/Shared/Projects/quercus/` are read-only.
  The training suite is in `../quercus-train-suite`.
- CI uses shared university runners. Keep jobs, transfers, and stored bytes low.
  Leave runner and pod settings alone.

## Scratch space

Check disk space before large work. Reuse the source downloads and installed toolchains.
Create a README.scratch in each scratch directory with the date, purpose, and steps to
regenerate its files. Ask before deleting scratch work. Keep any results cited in the repo.

The older native Clang test and profile helpers are in `../tmp/clang-port/`. If you
benchmark on the Mac, run on AC power with Docker Desktop closed. Rotate the test order,
compare outputs, and report the median and spread.
