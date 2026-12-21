<div align="center">

<img src="docs/assets/app-icon.png" width="96" height="96" alt="Screen Quick Split application icon">

# Screen Quick Split

**Two independent macOS workspaces on one physical monitor.**

Adjust their proportions. Share one workspace. Return to full width with one toggle.

![Platform: macOS](https://img.shields.io/badge/platform-macOS-333333)
![Interface: SwiftUI and AppKit](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-007AFF)
![Required macOS build: 26B131](https://img.shields.io/badge/macOS%20build-26B131-666666)

[Overview](#overview) · [Comparison](#comparison) · [Architecture](#architecture) · [Compatibility](#compatibility) · [Setup](#setup) · [Development](#development)

**[Download technical previews](https://github.com/yaruchyo/ScreenQuickSplit/releases)** · [Installation guide](docs/installation.md)

</div>

## Overview

Screen Quick Split is a native macOS application that divides an external monitor into two independently usable, separately shareable workspaces: **Presentation** and **Private**. Choose their proportions using presets or a draggable divider, then return to a full-width workspace with the Presentation mode toggle.

<p align="center">
  <img src="docs/assets/application-preview.png" width="680" alt="Screen Quick Split interface showing a Dell U3425WE, the 2560 × 1440 Presentation and 880 × 1440 Private workspace preview, split presets, and the Presentation mode toggle">
</p>

<p align="center"><em>Application UI preview rendered from the production SwiftUI view with sample data. Choose a preset or drag the divider to adjust the split.</em></p>

The project combines software-created displays with macOS's native presentation-output mechanism. The physical monitor shows the composed workspaces **without remaining an additional usable desktop underneath them**.

A primary use case is presenting from an ultrawide: share a conventionally sized workspace while keeping notes, chat, and reference material beside it. Your MacBook screen remains available as another workspace.

> [!NOTE]
> The verified setup is a MacBook and Dell U3425WE over direct Thunderbolt, on reviewed macOS build **26B131**. Other displays appear in the selector, but that does not establish compatibility. See [Compatibility](#compatibility) before building or setting up the application.

### Choose your split

| Layout | Intended use | Example on a 3440 × 1440 display |
| --- | --- | --- |
| **50 / 50** | Two equally sized workspaces | 1720 + 1720 pixels wide |
| **74 / 26** | A presentation area with room for notes | 2560 + 880 pixels wide |
| **90 / 10** | A large main workspace and narrow side area, where supported | 3096 + 344 pixels wide; **unsupported on the verified setup** |
| **Custom** | Adjust the divider to suit your work | Custom 65/35 was exercised on the verified setup |

The 74/26 preset uses the exact ratio **32/43**. On the Dell's 3440 × 1440 desktop, it produces a **2560 × 1440, 16:9 Presentation workspace**. On other dimensions, it scales proportionally; it does not automatically preserve 16:9.

- **Preview before applying.** Dragging changes the preview; releasing the divider commits the layout when Split is active.
- **Resize an active session.** Presets and custom splits update the existing workspaces.
- **Remember your preference.** Split ratios are saved per monitor serial. Edits in Idle or Full mode are saved for the next activation.
- **Use native arrangement.** Arrange workspaces through macOS Display Settings. Full and Split arrangements are remembered during the session.
- **Keep windows recoverable.** The app manages placement as workspaces change size, respecting subsequent user movements where possible.
- **Control it from the menu bar.** The main window and menu-bar controls share the same session state.

### Workspace modes

| Mode | Independently usable desktops | External monitor |
| --- | --- | --- |
| **Split** | MacBook, Presentation, Private | Two side-by-side workspaces at the selected proportions |
| **Full** | MacBook and full-width Presentation | One workspace filling the monitor |
| **Released** | Ordinary physical displays | Normal extended desktop |

Turning Presentation mode off releases capture and restores the native monitor. The menu bar app stays open. The next activation prepares a new session. Stop sharing and recording before switching; verify the selected source again afterwards.

## Comparison

Several products solve parts of this problem. The useful distinctions are whether the regions are independent desktops, how their contents reach the monitor, and what happens to the original physical desktop.

| Approach | Examples | Typical behavior | Screen Quick Split's approach |
| --- | --- | --- | --- |
| **Window zones** | Dell Easy Arrange; DisplayFusion monitor splits | Positions or maximizes windows within regions of an existing desktop. | Creates separate macOS display sources, rather than only controlling window bounds. |
| **Region sharing** | ZoneShare; RegionMirror; Viewport | Captures a selected region and exposes it through a sharing window, camera, or virtual display. | Provides independent working desktops; Presentation is not a crop of the physical desktop. |
| **Virtual-display viewers** | BetterDisplay's documented two-PIP setup; Telas; DeskPad | Creates virtual desktops and shows them in windows on a physical desktop. | Makes the physical monitor an output-only destination, without an additional usable desktop behind the composition. |
| **Configurable virtual monitors** | Virtual Display Pro | Offers virtual monitors, resizable viewers, Full Screen, and Split View. | Integrates adjustable partitioning and retained Full/Split switching. Equivalent output-only behavior is not established by the other product's listing. |
| **Hardware PBP** | Monitors with Picture-by-Picture | Combines separate video inputs on one panel. | Composes the workspaces in software over the existing connection, with hardware PBP off. |

**Screen Quick Split also creates virtual displays.** Its defining choice is how those displays are presented on the physical monitor and retained across mode changes.

BetterDisplay explicitly documents that its two-PIP setup leaves the original desktop underneath. Telas already implements split/join controls and window movement; its current implementation uses overlays and removes its virtual-display objects when joining. DeskPad focuses on a dedicated sharing display inside an application window.

The trade-off is compatibility: Screen Quick Split relies on a narrowly reviewed native output path and a display-role prerequisite. These are architectural comparisons, not performance rankings or claims that other products cannot provide similar features.

<details>
<summary><strong>Comparison sources — reviewed November 2026</strong></summary>

- [BetterDisplay: splitting a physical monitor](https://betterdisplay.pro/guide/faq/virtual-streaming/split-physical-monitor/)
- [Telas: workflow and limitations](https://github.com/eduardoworrel/telas), [reviewed implementation](https://github.com/eduardoworrel/telas/blob/79d753db28214afdc935ba544b6c4da43d099590/Sources/Telas.swift)
- [DeskPad: dedicated sharing display](https://github.com/Stengo/DeskPad)
- [Virtual Display Pro](https://apps.apple.com/us/app/virtual-display-pro/id6467809379?mt=12)
- [Viewport](https://stem.ps/viewport/), [ZoneShare](https://zoneshare.app/), [RegionMirror](https://regionmirror.com/)
- [Dell DDPM for macOS](https://www.dell.com/support/kbdoc/en-us/000201067/dell-display-and-peripheral-manager-for-macos)
- [DisplayFusion monitor splitting](https://www.displayfusion.com/Features/MonitorSplitting/)

</details>

## Architecture

The application separates desktop creation, capture, composition, and physical output:

```mermaid
flowchart TB
    UI["SwiftUI / AppKit controls"] -->|"Typed commands and confirmed state"| H["Session helper"]
    H --> P["Presentation virtual display"]
    H --> V["Private virtual display"]
    P --> CP["ScreenCaptureKit"]
    V --> CV["ScreenCaptureKit"]
    CP --> C["Core Animation composition"]
    CV --> C
    C --> O["Native output attachment"]
    O --> M["Physical monitor · output-only"]
```

*Split-mode pipeline. The MacBook display remains an independent desktop.*

1. **Desktop creation.** Two `CGVirtualDisplay` objects provide Presentation and Private. The renderer resolves the target dimensions and requested ratio into one geometry value used by topology, capture, composition, and window placement.
2. **Capture and composition.** ScreenCaptureKit captures the source displays. IOSurface-backed frames are presented through Core Animation layers in a concealed composition window.
3. **Physical output.** A guarded SkyLight bridge configures independent output and directs the helper's window content to the selected physical monitor.
4. **Retained transitions.** Full/Split changes and resizing reuse the virtual-display objects. Capture and display modes are updated, and readiness requires the confirmed layout and fresh frames for that geometry.

### Session behavior

Full is an internal preparation state: Presentation fills the output and Private is a mirrored follower. Turning Presentation mode off ends the session; Presentation windows return to the monitor and Private windows move to the MacBook. Move them back manually if needed in the next session.

The app keeps preview intent, in-flight requests, and confirmed state separate. A requested layout is not treated as applied until the helper confirms it. Output publication is gated during transitions and failures; uncertain cleanup retains the resources needed to retry.

<details>
<summary><strong>Native output attachment details</strong></summary>

The output bridge uses this sequence:

1. `SLSConfigureDisplayIndependentOutput` in a committed display-configuration transaction.
2. `SLSSetPresentationDisplayApp` to select the helper's window source by application/window-owner name.
3. `SLSSetPresentationDisplay` to enable presentation on the destination.

The selector is name-based, not an exact-window authorization token. The helper constrains the source set to one eligible composition window and checks the destination and output state.

Before enabling this path, the bridge verifies the macOS build, framework UUIDs, and reviewed function bytes. Release disables presentation, clears the source selection, and restores the display role when the session still owns that restoration. External handoffs and removed destinations follow separate cleanup paths.

See [`ScreenQuickSplitOutputBridge.m`](Sources/OutputBridge/ScreenQuickSplitOutputBridge.m), [`ProcessNameOutputAttachment.swift`](Sources/SessionRenderer/ProcessNameOutputAttachment.swift), and [`OutputAttachmentSession.swift`](Sources/SessionRenderer/OutputAttachmentSession.swift).

</details>

## Compatibility

| Requirement | Current boundary |
| --- | --- |
| **macOS** | Reviewed build **26B131**, with matching framework binaries |
| **Computer** | MacBook with its built-in display active |
| **Verified monitor** | Dell U3425WE, unscaled 3440 × 1440, direct Thunderbolt |
| **Monitor configuration** | PIP/PBP and Screen Partition off; extended desktop before activation |
| **Other displays** | Additional ordinary external monitors are rejected during preparation |
| **Permissions** | Accessibility and Screen Recording for **Screen Quick Split Helper** |
| **Output prerequisite** | Eligible display-role classification; first-run Setup configures/restores the Dell prerequisite |

Monitor discovery and dimensions are generalized in code. Other brands, scaled/HiDPI targets, and broader display configurations have not been validated. The Swift package's deployment minimum is not the output backend's runtime support.

The recorded 0.5.4 development trial exercised 74/26, 50/50, and custom 65/35 with unchanged virtual-display IDs. macOS rejected the 344 × 1440 Private mode requested by 90/10; the final attempt was declined before changing the working session. The subsequent 0.5.5 refactor passed hardware-free and installed-helper checks, but that live resize sequence was not repeated for 0.5.5. See [recorded validation](.agents/skills/screenquicksplit-macos/references/split-validation.md).

## Setup

### Install a downloadable preview

When published, [GitHub Releases](https://github.com/yaruchyo/ScreenQuickSplit/releases) provides an
Apple Silicon DMG and checksum. Copy the app to Applications, then use **Setup…** for
compatibility checks, administrator-authorized display configuration, restoration,
and helper permissions. Running the packaged app requires no Python or compiler tools.

These builds are **ad-hoc signed and not notarized**. macOS may require explicit
launch approval for both the app and its embedded helper; updates can require
permission grants again. See the [installation guide](docs/installation.md) for
the workflow, limits, and how to restore the original display configuration.

### Build and install

Build tooling requires **Python 3.12 or 3.13**, **Xcode Command Line Tools**, and a configured code-signing identity. Run these commands from the repository root.

Inspect the signing configuration:

```sh
python3 -B tools/setup_signing.py --status
```

Use [`tools/setup_signing.py`](tools/setup_signing.py) with `--identity` to select an installed signing identity, or explicitly use `--create-local` to create/configure a local development identity in your user Keychain. Keep the identity stable across rebuilds for permission continuity.

Build the signed bundle:

```sh
python3 -B tools/build.py
```

Output: **`dist/Screen Quick Split.app`**.

Quit any running copy normally before installing:

```sh
python3 -B tools/install.py
```

The installer places the application in `/Applications`. Build and installation do not apply display-role configuration or grant privacy permissions.

### Configure the verified Dell setup

Open **Setup…** for display configuration, restoration, and helper permissions.
Follow the [installation guide](docs/installation.md#first-run-setup), which also
covers reconnecting, permission rechecks, and uninstalling.

[`tools/display_role.py`](tools/display_role.py) remains available for source-based
maintenance using the same receipt and lock. Its reinstall behavior differs from
the app; see [maintenance notes](docs/installation.md#source-based-maintenance).

## Usage

| Action | Result |
| --- | --- |
| Select a monitor | Chooses the output; release an existing session before changing it |
| Choose a preset or drag the divider | Previews/saves the next split, or applies it when Split is active |
| Turn **Presentation mode on** | Prepares the session if needed, then enters Split |
| Share **Screen Quick Split Presentation** | Selects the presentation workspace in a meeting app that supports display sharing |
| Turn **Presentation mode off** | Releases the virtual desktops and restores the native monitor |
| Choose **Release native session** | Restores ordinary display operation |

The application starts idle. After reconnecting the monitor, activate Presentation mode explicitly. Existing target-display windows initially move into Presentation, leaving Private available for supporting material.

### Practical limits

- **Sharing selection matters.** Private is a workspace name, not an access-control boundary. Verify the source and preview in your meeting app; compatibility with every capture application is not established.
- **Fullscreen windows need attention.** Leave native fullscreen on affected windows before switching modes or resizing workspaces.
- **Window placement is best effort.** Applications may impose minimum sizes or reject Accessibility operations. Subsequent user movement can change what is restored.
- **Some sizes are unavailable.** Known unsupported modes can be rejected before changing the session. A new custom size may fail later and require recovery or release.
- **Timing has a defined boundary.** Capture diagnostics and request-to-reply timings do not measure physical panel latency. Selected 120 Hz modes do not prove sustained 120 fps output.

## Development

| Path | Responsibility |
| --- | --- |
| [`Sources/ScreenQuickSplitApp/`](Sources/ScreenQuickSplitApp/) | SwiftUI/AppKit controls, preferences, and helper communication |
| [`Sources/ScreenQuickSplitProtocol/`](Sources/ScreenQuickSplitProtocol/) | Typed commands, responses, and split configuration |
| [`Sources/SessionCore/`](Sources/SessionCore/) | Hardware-free session policy, geometry, layout, and placement rules |
| [`Sources/SessionRenderer/`](Sources/SessionRenderer/) | Virtual displays, capture, composition, and window management |
| [`Sources/OutputBridge/`](Sources/OutputBridge/) | Guarded private macOS output integration |
| [`tools/`](tools/) | Build, signing, installation, setup, and diagnostics |
| [`tests/`](tests/) | Native and tooling tests |

With [uv](https://docs.astral.sh/uv/) installed, run the hardware-free checks and tests:

```sh
uv run python -B tools/test.py
```

The runner selects XCTest or the Command Line Tools runners and includes architecture and repository-navigation checks. Live display behavior requires separate validation on the target setup.

To build an ad-hoc-signed DMG locally:

```sh
CODE_SIGN_IDENTITY=- python3 -B tools/build.py
python3 -B tools/package_dmg.py
```

See [releasing](docs/releasing.md) for version validation, GitHub Actions, and prerelease publication.

See the [product contract](.agents/skills/screenquicksplit-context/references/product.md), [architecture guidance](.agents/skills/screenquicksplit-architecture/SKILL.md), [major experiments](EXPERIMENTS.md), and [open technical decisions](.agents/open-questions.md) for implementation context.

## License

Copyright © 2026 [yaruchyo](https://github.com/yaruchyo).

Screen Quick Split is available under the [Business Source License 1.1](LICENSE)
(`BUSL-1.1`), with an Additional Use Grant for personal, noncommercial production use.

- **Personal use:** individuals may use the app for their own noncommercial purposes.
- **Non-production use:** permitted for everyone, including business testing and evaluation.
- **Business or organizational production use:** including everyday use for an employer
  or client, requires a separate commercial license from `yaruchyo` before the transition.
- **After four years:** each specific version becomes available under the MIT License,
  allowing commercial use. The period starts with that version's first public distribution
  under BSL; later releases do not restart the clock for older versions.

The standard BSL terms permit copying, modification, and redistribution subject to
the license. This is source-available software before its MIT transition. The full
license, including the future MIT text, is included in the application and DMG.
For commercial licensing, contact `yaruchyo` through the
[project repository](https://github.com/yaruchyo/ScreenQuickSplit).
