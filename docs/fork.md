# This fork: build, install, update

[Am0stafa/Shoot](https://github.com/Am0stafa/Shoot) is an
unofficial fork of [sw33tLie/macshot](https://github.com/sw33tLie/macshot),
used as a daily driver built from source on Apple silicon. It doesn't update
itself and isn't affiliated with upstream. What it changes is listed in
[FORK-CHANGES.md](../FORK-CHANGES.md).

## Branches

- **`production-ready`** is where the fork's work lands: upstream plus the
  fork's commits. It changes only by merging pull requests, and is never
  rebased or force-pushed.
- **`main`** is the default branch on GitHub. It has held the fork's code
  since [pull request #1](https://github.com/Am0stafa/Shoot/pull/1), so it no
  longer mirrors upstream's `main`. It changes only by merging pull requests
  from `production-ready`, with **Create a merge commit**.
- Work happens on branches from `production-ready`, merged back through a
  pull request so fork CI runs first.

One-time GitHub setup, done by the repository owner: enable Actions in the
repository's **Actions** tab, so fork CI runs.

## Install on a Mac

With Xcode 26 or later installed:

```bash
git clone https://github.com/Am0stafa/Shoot.git ~/Developer/repos/Shoot
~/Developer/repos/Shoot/scripts/build-local.sh --setup
```

`--setup` does these steps in order:

1. Checks that a full Xcode is selected (not the Command Line Tools), that
   it is version 26 or later, and that there is room for a build.
2. Offers to create the "macshot Local Signing" identity (see
   [Signing identity](#signing-identity)). It says what changes first, and
   macOS asks for your password once.
3. Builds the app, checks the bundle, installs `/Applications/macshot.app`,
   opens it, and prints what to do next.

On first launch, grant Screen Recording when macshot asks. Microphone, camera
and keystroke permissions are asked for when you first turn those recording
options on.

## Update

```bash
cd ~/Developer/repos/Shoot
git checkout production-ready && git pull --ff-only
scripts/build-local.sh
```

If macshot is running, from anywhere, the script asks whether to quit it
before the build starts. It then quits it the way Quit macshot does:

- Exports and history writes finish first.
- A recording in progress is stopped. Its take is kept in macshot's
  recordings folder, but it isn't opened in the editor or saved where takes
  usually go. Find it in Finder (**Go › Go to Folder…**) under
  `~/Library/Containers/com.sw33tlie.macshot.macshot/Data/Library/Application Support/com.sw33tlie.macshot/Recordings/`
  (`com.sw33tlie.macshot.offline` for the offline app).
- Open windows close without asking to save. An image editor's capture that
  wasn't copied, saved or added to history is lost, with its annotations.
  So while macshot has a window open (an image or video editor, minimized
  or not, or Settings; macshot then shows in the Dock), the script asks
  again just before it quits, even with `--quit` or a yes given before the
  build. Without a terminal, it stops instead.
- A copy built before macshot kept every open editor in the Dock (its
  `Info.plist` has no `MacshotDockShowsOpenEditors`) can leave the Dock
  while a minimized editor is still open. The script can't tell whether one
  is, so it treats that copy the same way: it asks again, and stops without
  a terminal. This happens once, on the first update from such a copy; quit
  it from its menu bar icon first if you'd rather not be asked.

Then it installs the new build and opens it again. It never kills the app;
after `MACSHOT_QUIT_TIMEOUT` seconds (default 120) it gives up and installs
nothing. Settings, history and permissions carry over.

| Option | What it does |
|---|---|
| `--quit`, `-y` | Quit a running copy without asking first, unless it has a window open or is an older build that may have one (above). Without a terminal, the script stops unless this is given. |
| `--no-open` | Install without opening the app. |
| `--build-only` | Build, sign and verify into `build/local` without installing. |
| `--offline` | Build `macshot Offline.app` (`com.sw33tlie.macshot.offline`), with no upload code. It has its own settings and permissions. |
| `--universal` | Build for Apple silicon and Intel. The default is this Mac's architecture only, which takes about half the time. |
| `--uninstall` | Remove the installed app. Settings, history and permissions stay. |

Environment variables:

- `MACSHOT_SIGN_IDENTITY` picks a signing identity: a certificate name, its
  SHA-1, or `-` for ad hoc.
- `MACSHOT_QUIT_TIMEOUT` changes how long the script waits for a running
  copy to quit.
- `MACSHOT_INSTALL_DIR` installs somewhere other than `/Applications`.

Every build is checked before it is installed:

- the bundle id;
- the embedded `macshotOCR.xpc` service and its `.ocr` id;
- the app's sandbox, with no sandboxed XPC service;
- no Google sign-in URL type in the offline app;
- no update feed;
- the revision stamp;
- the `MacshotDockShowsOpenEditors` key, so the next update can trust the
  installed copy's Dock icon;
- the architectures.

The build log is `build/local/build.log`.

**Settings › About** shows which code is running, for example
`Version 4.5.0-beta.2 (1066, production-ready@37ba6f4280)`. The build number is
the commit count. `-dirty` means the build included uncommitted or untracked
files. Copy Screen Info includes the same line.

## One copy at a time

macOS keys each permission to the bundle id and the code signature of the
copy you granted it to. If two copies share a bundle id, they fight over one
grant. So keep a single copy, `/Applications/macshot.app`.

- **LaunchServices.** After installing, `build-local.sh` unregisters stale
  copies with the same bundle id from LaunchServices. It covers this
  repository's worktrees, Xcode's DerivedData and the temporary folders.
  Copies anywhere else, such as another `/Applications` copy, are listed and
  never touched. Without this, a notification click or a `macshot:` link
  could open an old build.
- **Running a build from Xcode (Cmd+R).** This works without an Apple
  account, because no target pins a team. But the build is signed ad hoc
  under the same bundle id. If you grant it a permission, the installed app
  loses that permission. Quit the installed app first, and afterwards reset
  the grant and grant it again to the installed app (see
  [Permissions](#permissions-troubleshooting)).
- **Probe scripts.** The `scripts/probe-*.sh` scripts use their own bundle
  ids, so they don't touch the daily driver's grants. Clean them up with
  `tccutil reset All <their bundle id>`.

## Signing identity

`scripts/create-local-signing-identity.sh` (run by `--setup`) puts a
self-signed **macshot Local Signing** certificate and its private key in the
login keychain. The certificate is trusted for code signing only. Builds
signed with it keep their permissions across rebuilds. An ad hoc signature
changes with every build, and so would the permissions.

Back the identity up. A new identity is a new signature, and macOS then asks
for every permission once more.

- **Back up:** in Keychain Access, open the login keychain, then **My
  Certificates**. Select **macshot Local Signing**, choose **File › Export
  Items…**, and save a `.p12` with a strong password. Keep the `.p12` in your
  password manager or an encrypted backup, not in the repository.
- **Restore on a new Mac:** double-click the `.p12` to import it into the
  login keychain. Then, in Keychain Access, open the certificate, expand
  **Trust**, and set **Code Signing** to **Always Trust**. The first build
  afterwards asks whether codesign may use the key; choose **Always Allow**.
- **Remove:** `security delete-identity -c "macshot Local Signing"`.

Don't share builds made with this identity. Other Macs don't trust the
certificate, and Gatekeeper blocks a copied or downloaded build (it would
need "Open Anyway"). Builds are for the Mac that made them.

## Syncing with upstream

```bash
scripts/sync-upstream.sh --no-push
```

The script does these steps in order:

1. Refuses to run if the working tree has uncommitted changes.
2. Makes the `upstream` remote fetch-only, with no tags, so upstream's
   release tags never reach the fork.
3. Lists the upstream commits that `production-ready` doesn't have.
4. With `--no-push`, leaves the fork's `main` on GitHub alone. Without it,
   the script still tries to fast-forward `main` to `upstream/main`, as when
   `main` was a mirror, and stops here because `main` has the fork's commits.
5. Previews conflicts.
6. Merges `upstream/main` into a new `sync/upstream-<DD-MM-YY>` branch, in a
   worktree under `~/Developer/worktrees/<checkout folder>/`
   (`~/Developer/worktrees/Shoot/` for the clone above).
7. Runs both test suites there, then prints the next steps:
   1. Push the branch and open a pull request into `production-ready`.
   2. Merge it with **Create a merge commit**.
   3. Rebuild.

Rules:

- Never rebase `production-ready`, and never squash a sync pull request.
  Keeping upstream's commits as they are keeps the next sync small.
- When a merge conflicts, keep the fork's build and signing changes and
  upstream's fixes. `Localizable.strings` files merge as a union through
  `.git/info/attributes`. On a fresh clone, add this line to that file:
  `macshot/*.lproj/Localizable.strings merge=union`.
- If upstream pins a `DEVELOPMENT_TEAM` again, set it back to `""`. The
  script warns about this, and `BuildConfigurationTests` and fork CI fail
  until it's fixed.
- Upstream changes `.github/workflows` often. Pushing those commits to the
  fork needs the `workflow` scope: `gh auth refresh -s workflow`.
- Fork notes go in `FORK-CHANGES.md`, never in `CHANGELOG.md`. Upstream
  edits the changelog constantly, and `build-local.sh` reads the version
  from its first heading.

## CI

- **`fork-ci.yml`** (this fork only) runs on pushes and pull requests to
  `production-ready`, weekly, and on demand. It runs:
  - the unit tests for both variants on Xcode 27.2 and macOS 27 (the
    `xcode-27` image), one job each;
  - the `build-local.sh` script tests;
  - `build-local.sh --build-only` for both variants, with the bundle checks.
    The job fails unless each build leaves its signed app;
  - shellcheck and actionlint;
  - a check that no target pins a development team.
- **`tests.yml`** (upstream's) checks Xcode 26, which upstream releases use.
  It runs on pull requests and on pushes to `main`.
- **`build-release.yml`** runs only in sw33tLie/macshot. To make sure it
  never runs in the fork, you can also turn it off there:
  `gh workflow disable build-release.yml -R Am0stafa/Shoot`.

## Permissions troubleshooting

Read the system log rather than guessing:

```bash
/usr/bin/log show --last 30m --style compact --predicate 'process == "tccd"' | grep -i macshot
```

Look for three things:

- `AUTHREQ_RESULT`: an `authValue` of 0 means denied and 2 means allowed.
- `Publishing <TCCDEvent …>`: which bundle id changed, and when.
- `Failed to match existing code requirement`: the stored grant belongs to
  another signature, either a different copy or an earlier identity. Reset
  that one service and grant it again to the installed app. No restart is
  needed:

  ```bash
  tccutil reset ScreenCapture com.sw33tlie.macshot.macshot
  open /Applications/macshot.app
  ```

If Screen Recording looks enabled but capture fails, remove macshot from the
list in System Settings with **−**. Then add `/Applications/macshot.app` back
with **+**.

To find every copy of the app on disk:

```bash
mdfind 'kMDItemCFBundleIdentifier == "com.sw33tlie.macshot.macshot"'
```

The app is sandboxed, so its data lives in
`~/Library/Containers/com.sw33tlie.macshot.macshot`. Terminal can't read that
folder without Full Disk Access. To get files out of it, open the folder in
Finder (**Go › Go to Folder…**) and copy them elsewhere.

## Crash reports

macOS writes crash reports (`.ips`) to `~/Library/Logs/DiagnosticReports`.
`build-local.sh` gives each build's dSYMs a folder of their own,
`build/local/dSYMs/<build>-<commit>[-dirty]-<date>-<time>/`, so a rebuild at
the same commit doesn't replace them. It keeps the 10 newest, and always
those of the installed build (named in `build/local/dSYMs/.installed`),
however many `--build-only` or dirty builds follow it.

1. Find the dSYM whose UUID matches the report's `macshot` image:

   ```bash
   dwarfdump --uuid build/local/dSYMs/*/macshot.app.dSYM
   ```

2. Symbolicate with that dSYM:

   ```bash
   atos -o build/local/dSYMs/<folder>/macshot.app.dSYM/Contents/Resources/DWARF/macshot \
     -arch arm64 -l <load address> <address>…
   ```

   You can also open the report in Xcode with the dSYM alongside.

## Xcode

- Don't accept Xcode's **Update to recommended settings**. The project keeps
  upstream's `LastUpgradeCheck`. Accepting rewrites `project.pbxproj` and
  conflicts with every upstream sync.
- Run the tests with `scripts/run-tests.sh` (add `--offline` for the offline
  variant). The tests need no permissions and no app. All of them take about
  20 minutes on an M1 Max; pass a class name to run only that.
