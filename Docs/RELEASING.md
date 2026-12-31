# Releasing PeekTran

Modelled on OmniVoice's flow: a DMG on GitHub Releases plus a cask in
`hdcola/homebrew-tap`. Self-signed (`OmniVoice Dev Signing`, see
`Docs/SIGNING.md`), not notarized. Nothing here is automated by CI; a release
is cut by hand on the Mac that holds the certificate.

| What | Where |
| --- | --- |
| Version | `Scripts/Info.plist`: `CFBundleShortVersionString` and `CFBundleVersion` (+1 per release) |
| Release notes | `CHANGELOG.md`: rename `Unreleased` to `X.Y.Z - date`, add a fresh `Unreleased` |
| Build | `Scripts/build_app.sh` then `Scripts/build_dmg.sh` → `build/PeekTran-X.Y.Z.dmg` (+ `.sha256`) |
| Package check | `Scripts/verify_package.sh build/PeekTran-X.Y.Z.dmg` |
| Release | GitHub Release `vX.Y.Z` on `hdcola/PeekTran`, DMG attached |
| Cask | `Casks/peektran.rb` in `hdcola/homebrew-tap`, from `Scripts/make_cask.sh` |

## Steps

1. PR `chore/release-X.Y.Z` from `origin/main`: bump `Scripts/Info.plist`, cut
   the changelog, update the version in `Docs/INSTALL.md` if it names one.
   Merge after CI is green. CI on a pull request only builds and tests; the
   packaging steps (app, DMG, `verify_package.sh`, cask) run on the push to
   `main`, so a packaging problem shows up there, not on the PR. Docs-only PRs
   (`*.md`, `Docs/`) skip the macOS job, and `build-test` reports "skipped".
2. On `main`: `./Scripts/build_app.sh`. It must print
   `==> codesigning with "OmniVoice Dev Signing"`; if it says ad-hoc, stop
   (testers would lose their permissions).
3. `./Scripts/build_dmg.sh`, then `./Scripts/verify_package.sh build/PeekTran-X.Y.Z.dmg`.
4. Install-test in a clean VM, offline from the repository:
   `PEEKTRAN_TEST_CONFIRM=1 Scripts/test_install.sh --dmg … --brew` and `--manual`
   (see `Docs/INSTALL.md`).
5. Tag the merge commit and publish (do not move or delete a published tag or
   swap the DMG after the cask hashed it; ship a new patch instead):

   ```bash
   git tag vX.Y.Z <merge commit> && git push origin vX.Y.Z
   gh release create vX.Y.Z build/PeekTran-X.Y.Z.dmg build/PeekTran-X.Y.Z.dmg.sha256 \
     --title "PeekTran X.Y.Z" --notes-file <notes>
   ```

   Notes: one line saying it is self-signed and not notarized, a link to
   `Docs/INSTALL.md` (the allow step), the model note (Hy-MT3 is downloaded at
   runtime, Apache-2.0, not bundled), then the `X.Y.Z` section of `CHANGELOG.md`.
6. Cask: in a checkout of `hdcola/homebrew-tap`, on a branch,
   `Scripts/make_cask.sh --version X.Y.Z --sha256 $(cut -d' ' -f1 build/PeekTran-X.Y.Z.dmg.sha256) > Casks/peektran.rb`,
   `brew style Casks/peektran.rb`, commit `chore(peektran): bump cask to vX.Y.Z`,
   push and merge. Add `peektran` to the tap README's cask list the first time
   (OmniVoice's `scripts/update-omnivoice.sh` can be copied as
   `update-peektran.sh`; replace names and the `.dmg` asset name).
7. Verify on a clean machine: `brew install --cask peektran`, allow, launch.

## One-time, before the first release

See "Making the repository public" below.

## Making the repository public

Do these in order; none of it is done by the packaging PR.

1. Read the pre-publication report (secrets, personal data, internal host names,
   local paths, old commits and PR refs carrying AI attribution) and decide
   what to rewrite. History rewrites and `refs/pull/*` cannot be edited by a
   push: GitHub keeps PR refs until the PR is removed or the repository is
   recreated (or GitHub Support purges them). Cleaning history first and
   publishing a fresh repository may be simpler than purging.
2. Settings → Code security: enable secret scanning and push protection.
3. Branch protection on `main` (PR required, CI `build-test` required).
4. Check the README / LICENSE / NOTICE once more as a stranger would read them.
5. Settings → Danger zone → Change visibility → Public.
6. Then cut the first release (steps above) and add the cask to the tap.
