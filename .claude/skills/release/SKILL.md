---
name: release
description: Cut a Mac Checkup release locally — bump or confirm the version, update CHANGELOG/README/CORE_API, build the app and DMG with scripts/make-dmg.sh, check the SHA-256, commit "Release X.Y.Z" and create the annotated tag vX.Y.Z, then STOP and hand Radu the exact push and `gh release create` commands. Never pushes or publishes itself. Use on "/release", "cut a release", "release 0.1.3", "ship a new version".
---

# /release — Mac Checkup

Repository: `/Users/raduiamandi/Projects/mac-checkup` (GitHub `iamandiradu/mac-checkup`, branch `main`).
Releases so far: v0.1.0, v0.1.1, v0.1.2 — each is one commit `Release X.Y.Z`, an annotated tag
`vX.Y.Z` with message `Mac Checkup X.Y.Z`, and a GitHub release titled `Mac Checkup X.Y.Z` with
`MacCheckup-X.Y.Z.dmg` and `MacCheckup-X.Y.Z.dmg.sha256` attached.

Hard rules:
- **Never run `git push` or `gh release create`.** Commit and tag locally, then print the commands for Radu.
- Do not switch branches or stash; other sessions may share this folder. If the tree has unrelated changes,
  stop and ask.
- Every `gh`/`git push` command you hand over is prefixed with
  `GH_TOKEN=$(gh auth token --user iamandiradu)` and uses `git -C /Users/raduiamandi/Projects/mac-checkup`.
- Never put a token value in a file or command line; only the `$(gh auth token ...)` substitution.

Below, `R=/Users/raduiamandi/Projects/mac-checkup`.

## 1. Preflight

```bash
git -C "$R" status --short
git -C "$R" branch --show-current
git -C "$R" fetch origin
git -C "$R" log --oneline origin/main..HEAD
git -C "$R" tag -l 'v*' --sort=-v:refname | head -3
```

- Must be on `main`, with no uncommitted changes outside what this release touches. Otherwise stop and ask.
- List the commits since the last tag (`git -C "$R" log --oneline <last-tag>..HEAD`); these feed the changelog.
  If there are none, tell Radu there is nothing to release and stop.

## 2. Version

The single source is `fallbackVersion` in `Sources/CheckupCore/Foundation/AppVersion.swift`;
`scripts/build-app.sh` reads it into `CFBundleShortVersionString`, and `scripts/make-dmg.sh` names the DMG from it.

- Current version: `sed -n 's/.*fallbackVersion = "\(.*\)".*/\1/p' "$R/Sources/CheckupCore/Foundation/AppVersion.swift"`
- If Radu named a version, use it. Otherwise propose a patch bump (fixes only) or minor bump (new features)
  from the commit list and **ask him to confirm** before editing anything.
- The new tag `vX.Y.Z` must not already exist (`git -C "$R" tag -l vX.Y.Z`).

Change the version in exactly these places (same set as the `Release 0.1.2` commit, e1bb8e3):
1. `Sources/CheckupCore/Foundation/AppVersion.swift` — `fallbackVersion = "X.Y.Z"`
2. `docs/CORE_API.md` — the same `fallbackVersion` line
3. `README.md` — the Status line `(version X.Y.Z)` and `MAC_CHECKUP_REF=vX.Y.Z`
4. `CHANGELOG.md` — new section at the top: `## X.Y.Z (YYYY-MM-DD)` with **Fixed** / **Added** / **Changed**
   groups, written in the existing plain style from the commits since the last tag. Show it to Radu.

Check nothing still names the old version where it should not: `grep -rn 'OLD_VERSION' "$R/README.md" "$R/docs/CORE_API.md" "$R/Sources/CheckupCore/Foundation/AppVersion.swift"`.

## 3. Test

```bash
cd "$R" && swift test
```

Stop on failure and report; do not release a red build.

## 4. Build the app and the DMG

`scripts/make-dmg.sh` already runs `scripts/build-app.sh` (release build, arm64, ad-hoc signed
`build/Mac Checkup.app`), then makes `build/MacCheckup-X.Y.Z.dmg`, verifies it and writes
`build/MacCheckup-X.Y.Z.dmg.sha256`. Use it; do not reimplement it.

```bash
"$R/scripts/make-dmg.sh"
```

Then check:

```bash
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$R/build/Mac Checkup.app/Contents/Info.plist"   # = X.Y.Z
(cd "$R/build" && shasum -a 256 -c "MacCheckup-X.Y.Z.dmg.sha256")
ls -lh "$R/build/MacCheckup-X.Y.Z.dmg"
```

The version in the app must equal X.Y.Z (the build reads the edited `AppVersion.swift`).
`build/` is gitignored, so the DMG is never committed.

## 5. Release notes

Write `build/release-notes-X.Y.Z.md` (gitignored; same format as `build/release-notes-0.1.1.md`):
the CHANGELOG section body without its `##` heading, followed by

```markdown
**Install**
Download `MacCheckup-X.Y.Z.dmg`, open it and drag Mac Checkup to Applications. It is not notarized: on first
launch, right-click the app and choose Open. Apple Silicon only, macOS 14 or newer.
```

Add the SHA-256 line from the `.sha256` file under it as `SHA-256: <hash>`.

## 6. Commit and tag locally

```bash
git -C "$R" add CHANGELOG.md README.md docs/CORE_API.md Sources/CheckupCore/Foundation/AppVersion.swift
git -C "$R" diff --cached --stat
git -C "$R" commit -m "Release X.Y.Z"
git -C "$R" tag -a vX.Y.Z -m "Mac Checkup X.Y.Z"
```

Stage only those four files (plus any file Radu explicitly asked to include).

## 7. STOP — hand over

Do not run anything below. Before listing it, check whether it already landed:
`GH_TOKEN=$(gh auth token --user iamandiradu) git -C /Users/raduiamandi/Projects/mac-checkup ls-remote --tags origin vX.Y.Z`.

Report: the version, the commit SHA (full 40 chars), the DMG path, size and SHA-256, and then:

❗ Push the commit and the tag:

```bash
GH_TOKEN=$(gh auth token --user iamandiradu) git -C /Users/raduiamandi/Projects/mac-checkup push origin main vX.Y.Z
```

(`~/.gitconfig` uses `gh auth git-credential` for github.com, which picks up `GH_TOKEN`.)

❗ Then publish the GitHub release with the DMG and checksum:

```bash
GH_TOKEN=$(gh auth token --user iamandiradu) gh release create vX.Y.Z \
  -R iamandiradu/mac-checkup \
  --verify-tag \
  --title "Mac Checkup X.Y.Z" \
  --notes-file "/Users/raduiamandi/Projects/mac-checkup/build/release-notes-X.Y.Z.md" \
  "/Users/raduiamandi/Projects/mac-checkup/build/MacCheckup-X.Y.Z.dmg" \
  "/Users/raduiamandi/Projects/mac-checkup/build/MacCheckup-X.Y.Z.dmg.sha256"
```

Substitute the real version everywhere before printing; never leave `X.Y.Z` in the handed-over commands.
Wait for Radu to say it is pushed and published; then optionally verify with
`GH_TOKEN=$(gh auth token --user iamandiradu) gh release view vX.Y.Z -R iamandiradu/mac-checkup --json assets`.
