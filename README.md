# Meticulous Dial

The UI on the Meticulous espresso machine's round display, in Qt Quick 6.4
(Debian bookworm), drawing straight on DRM/KMS. The app is in `qt/`: the C++
host in `qt/src`, the UI in `qt/qml`. It ships as the arm64 package
`meticulous-dial`, which meticulous-machine builds and installs in the image.

## Met Mods

**Unofficial.** Met Mods are not made, tested or supported by Meticulous.

This fork adds the following to the Dial and its backend, each with a switch in
Experimental → Met Mods:

- **scale 0.01 g**: the weight to two decimals.
- **double tare**: a double tare opens the full scale.
- **vessels**: save your vessels by weight. With **use vessels** on, the scale
  takes off a vessel's weight, and while heating it opens the scale when you put
  one down, closing it 5 s after you take it off.
- **Profile Features**: change and save a profile's values while heating and
  after a shot (hold the knob on the graph). During a shot, a ghost needle shows
  the previous shot's pressure, with how far your weight is ahead or behind. After
  it, the previous shot is drawn faintly under the new one.

### Install

Turn on SSH in config → Advanced Settings, where ROOT PASSWORD shows the
password. Log in to the machine as root and run:

```sh
curl -fsSL https://raw.githubusercontent.com/mfleyfel/meticulous-dial/main/install-met-mods.sh -o /tmp/install-met-mods.sh
sh /tmp/install-met-mods.sh
```

It installs the latest release of the Dial and of the backend, only on an idle
machine, and refuses a download that doesn't match its SHA-256.

An OS update boots a fresh image with Meticulous' own packages, which removes
Met Mods. Your settings and vessels are kept; run the script again to get
Met Mods back.

### Releases

Every push to a branch other than `main` (or the copies of Meticulous'
branches) here and in the backend fork builds a pre-release,
`met-mods-<commit>`. `sh /tmp/install-met-mods.sh --pre` installs the newest
ones, for testing.

Merging a tested branch into `main` makes its pre-release the latest release,
unchanged: what's released is the build that was tested. Merge with a merge
commit or a fast-forward: a squash or rebase merge has no pre-release, and
releases nothing.

## Building

- Build, run on a PC, deploy to a machine, package:
  [docs/qt-migration/README.md](docs/qt-migration/README.md)
- The checks every pull request runs, and where a new test goes: [AGENTS.md](AGENTS.md)
- Tests in detail: [docs/qt-migration/TESTING.md](docs/qt-migration/TESTING.md)
- Why Qt and how the app is built: [docs/qt-migration/DECISIONS.md](docs/qt-migration/DECISIONS.md)

Everything builds in Docker from Linux or WSL:

```bash
bash qt/scripts/build.sh          # qt/build/amd64 and qt/build/arm64
bash qt/scripts/package-deb.sh    # qt/build/meticulous-dial_<version>_arm64.deb
```

## Commits and releases

Commits follow [Conventional Commits](https://www.conventionalcommits.org/)
(`type(scope): subject`, checked by commitlint; `npm run commit` asks for each
part). semantic-release sets the release version in `package.json` on `beta`
and `master`; the Dial and its package take their version from there.
`npm install` once sets up the commit hook (husky).
