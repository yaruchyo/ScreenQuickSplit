# Install the technical preview

Download the Apple Silicon DMG and `SHA256SUMS.txt` from
[GitHub Releases](https://github.com/yaruchyo/ScreenQuickSplit/releases).
Release files appear after a merged pull request passes the release workflow.
GitHub's automatically generated source archives are not installers.

The [Business Source License 1.1](../LICENSE) permits personal, noncommercial
production use and all non-production use, including business evaluation. Business
or organizational production use requires a separate commercial license until the
specific version transitions to MIT, four years after its first public distribution.
The DMG includes `LICENSE.txt`; the installed app retains it in `Contents/Resources`.

The preview includes the application, its native helper, and first-run display
setup. **Python, Xcode, Homebrew, and a repository checkout are not required to
run it.** The app is ad-hoc signed, not notarized or signed with Developer ID.

## Check compatibility first

- Apple Silicon MacBook, with its built-in screen active.
- Matching SkyLight and CoreDisplay binaries. Setup checks the frameworks and eight functions rather than the macOS build number. An update that changes these binaries may require a new app version.
- One unscaled Dell U3425WE at **3440 × 1440**, connected directly over Thunderbolt.
- PIP/PBP and Screen Partition **off**; ordinary extended desktop before activation.

Other displays may appear in the selector, but are not established supported
configurations. The first-run compatibility check cannot prove physical output
quality, performance, or meeting-app behavior.

## Copy and open

1. Quit any previous Screen Quick Split instance normally so it can release its session.
2. Open the DMG and drag **Screen Quick Split.app** to **Applications**.
3. Eject the DMG. Open the app from Applications, not from the mounted image.
4. If macOS blocks the unnotarized app, open **System Settings → Privacy & Security**
   after the launch attempt and use **Open Anyway**, if offered. Confirm the next prompt.

The nested **Screen Quick Split Helper** may require separate launch approval.
If the app reports that the renderer cannot start, quit the app, use Finder's
**Show Package Contents**, and open
`Contents/Helpers/Screen Quick Split Helper.app`. Approve that helper through
Privacy & Security if prompted, then reopen the main app. The helper started
without its normal transport exits without activating a display session.

An organization-managed Mac may prohibit this approval. Do not disable Gatekeeper
or SIP. A downloaded/quarantined build's complete approval flow still needs to be
validated on a supported Mac; a local build or CI packaging pass does not test it.

## First-run Setup

The app opens Setup when prerequisites are missing. You can reopen it with **Setup…**
in the main window or through Settings.

1. **Compatibility:** confirm the reviewed output backend is available and select
   the connected Dell. A different OS build is unsupported even if the app opens.
2. **Display configuration:** if the runtime role is not ready, choose
   **Configure Display…**. macOS requests administrator authorization. This installs
   a Dell-model `DisplayIsTV` override and preserves any previous file and metadata.
3. **Reconnect and recheck:** reconnect the monitor, then choose **Refresh**.
   The installed file and runtime role are separate checks. If the role remains
   unconfirmed, leave Presentation off and inspect the setup message; do not assume
   an installed override means the output is ready.
4. **Permissions:** grant **Accessibility** and **Screen Recording** to
   **Screen Quick Split Helper** under Privacy & Security. Choose **Restart / recheck**.
5. Choose **Done**, pick a split, and turn **Presentation mode on**.

Setup does not automatically activate Presentation mode. Display configuration is
available only when the helper owns no session resources. It persists after quitting
and applies to the Dell model, not just a single serial number.

The 74/26, 50/50, and custom 65/35 configurations have prior validation on the target
setup. The advertised 90/10 preset creates a narrow mode macOS rejects there.

## Sharing and returning to normal

Select **Screen Quick Split Presentation** in the meeting application's display
picker and check its preview. Private is a workspace name, not a security boundary.

- Turn Presentation mode **off** for a full-width retained workspace.
- Choose **Release native session** to return to ordinary physical desktops.
- To remove the persistent prerequisite, release the session and choose
  **Setup… → Restore Original Configuration…**, authorize, and reconnect the monitor.

The original backup is retained at
`~/Library/Application Support/ScreenQuickSplit/setup/display-role/`.
The native setup and `tools/display_role.py` share this receipt and lock. Restore
refuses to overwrite a configuration changed by another tool. Keep the receipt if
an operation fails; it is needed for recovery.

## Updating or uninstalling

Quit normally before replacing the app. Ad-hoc-signed builds can have different
permission identities, so an update may require granting the helper's permissions
again. Use Setup to see effective permission status.

To uninstall, release the session, restore the display configuration if it was
installed by this app, then quit and remove the app from Applications. Removing the
app alone does not undo a model-wide display override.

## Verify the download (optional)

With the DMG and checksum file in the same directory:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

Checksums detect changes to the downloaded bytes; they are not an Apple signing identity.

## Source-based maintenance

`tools/display_role.py` is a developer maintenance utility requiring Python and
Command Line Tools. Its `build`, `status`, `prepare`, `install`, and `restore`
commands use the same receipt and operation lock as native Setup.

After restoration, the app can reinstall using the retained first backup if the
current override still matches the saved original. The Python utility deliberately
requires archiving a restored receipt before preparing a new one. Prefer the app
for reinstalling with the existing backup; do not delete the receipt to bypass an
integrity or conflict error.
