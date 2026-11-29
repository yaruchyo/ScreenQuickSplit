# Build and install

Build from repository root using Swift **6.4.2 Command Line Tools**. Full Xcode is
not installed; SwiftPM plus bundle scripts is the maintained command-line workflow.
Run these checks after source integration:

```sh
python3 -B tools/test.py --native-only
python3 -B tools/build.py
python3 -B .agents/skills/screenquicksplit-development/scripts/validate_repository.py
```

`tools/build.py` compiles release products under `build/swift`, assembles
`dist/ScreenQuickSplit.app`, signs helper then outer app and validates the bundle.
`tools/signing.py` supplies shared logic; `tools/setup_signing.py --status` inspects
the configured identity. Read `tools/check_signing.py` before its build/signing check.
Reuse the certificate; signing setup is an explicit separate action.

For an authorized update, quit app/helper cleanly, then run
`python3 -B tools/install.py`. It stages and verifies replacement at
`/Applications/ScreenQuickSplit.app`, retains the previous bundle and restores it
on verification failure. Installation acceptance is still pending.

With the app closed, the authorized installed-runtime check is:

```sh
/Applications/ScreenQuickSplit.app/Contents/MacOS/ScreenQuickSplit --version
/Applications/ScreenQuickSplit.app/Contents/MacOS/ScreenQuickSplit --check-installation
```

Status/Quit validates the installed transport and reports permissions/provider
availability. It does not prepare displays or establish physical output. Open through
LaunchServices for the subsequent user-controlled live acceptance sequence.
