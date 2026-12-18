# Product contract

Screen Quick Split presents two independent workspaces on a selected external
display. A configurable vertical divider divides its width into Presentation and
Private workspaces; Full uses the complete width.

| Mode | Usable desktops | External display image |
|---|---|---|
| Split | Built-in display, Presentation, Private | Two side-by-side workspaces at the requested split |
| Full | Built-in display, one full-width workspace | One workspace occupying the full output |

## Split interaction

- Edit the split directly in the display preview. Dragging updates the draft;
  releasing the divider or choosing a preset commits one request when Split is active.
- Presets are **50/50**, **74/26** and **90/10**. The 74/26 label represents the exact
  fraction **32/43**, giving 2560+880 on a 3440-wide display. It scales proportionally
  on other widths; it is not an adaptive 16:9 preset.
- Idle/Full edits save the preference for the next activation. Active edits are saved
  after the helper confirms the applied split. Preferences are currently keyed by
  monitor serial; they are separate from in-session display-arrangement memory.
- Mode availability constrains the divider. Known unsupported modes are declined
  before disturbing a working session; a failure after mutation uses normal recovery.
- Release the retained session before selecting a different output display.

## Current compatibility boundary

The verified setup remains a MacBook with its built-in display active and one
unscaled Dell U3425WE at 3440×1440 over direct Thunderbolt. PIP/PBP and Screen
Partition stay Off. Accessibility and Screen Recording grants are required, along
with the display-role prerequisite managed by the application's native Setup flow
or [`display_role.py`](../../../../tools/display_role.py). Both share the same backup
receipt and lock. Setup requires explicit action and administrator authorization;
installed bytes do not confirm runtime eligibility. See the
[installation guide](../../../../docs/installation.md) for non-notarized DMG setup.

The backend is pinned to reviewed macOS build **26B131** and matching framework
binaries. The dropdown lists other external displays and dimensions are derived
from the target, but this does not establish compatibility: preparation still
requires a built-in display and rejects additional ordinary external monitors.
Scaled/HiDPI targets and other brands have not been validated. The setup utility
remains Dell-specific. See [macOS integration](../../screenquicksplit-macos/SKILL.md)
for mode and identity constraints.

The verified splits include 74/26, 50/50 and custom 65/35. On this configuration,
90/10 requests a 344×1440 Private desktop that macOS marks unsupported; the preset's
presence is not a promise that every display can use it.

## Session contract

Retained virtual objects and a mirrored Private follower in Full are acceptable;
an additional hidden usable desktop is not. Native Display Settings controls
arrangement. Whole-Presentation sharing must exclude Private, including transitions.

Launch idle. Presentation On → Prepare → Split. Off → verified release → idle with native displays. Full remains an internal retained state, not the toggle's Off destination. Release ends in-session placement memory; Private windows move to the laptop.
Reconnect leaves ordinary extended displays until an explicit On action.
Preserve user window placement and per-mode layout; initially move target-display windows to
Presentation and leave Private empty. Full keeps Private windows recoverable.

Attachment must avoid a picker, cursor warp, focus theft and visible carrier.
Warm switching targets under two seconds through visible physical output; this is
a product target, not a measured latency guarantee. New ordinary windows should
normally use Presentation without overriding deliberate application/user placement;
this is intended behavior, not a claim of an implemented new-window routing policy.
