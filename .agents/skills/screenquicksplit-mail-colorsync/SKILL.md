---
name: screenquicksplit-mail-colorsync
description: "Diagnose Mail hangs, ColorSync activity or colour issues after virtual display changes."
---

# Mail and ColorSync

- [Display identity](../../../Sources/SessionRenderer/Displays.swift): keep vendor, product and serial stable across sessions and resizes.
- [Original Mail repair](references/investigation-decisions.md#original-mail-repair): check for a sustained ColorSync wait before changing AX behavior.
- [Colour pipeline](references/investigation-decisions.md#colour-comparison-and-retained-decision): preserve SDR capture and default colour spaces. Layer headroom is separate.
- [Placement and recovery](references/investigation-decisions.md#placement-and-recovery-are-separate-diagnoses): distinguish window geometry from a Mail hang.

Profile repair is exceptional. Require authorization, verified obsolete identities and
backups. Preserve physical and current profiles, including offline displays.
See [targeted repair](references/investigation-decisions.md#targeted-legacy-profile-repair)
and [macOS constraints](../screenquicksplit-macos/SKILL.md).
