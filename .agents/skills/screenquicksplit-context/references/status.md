# Current status and next gates

**User-verified native refactor:** after the bounded AX correction, the user answered
“Everything works; released” to the main/menu toggle and reconnect test. Native
Prepare/Split/Release and clean shutdown are logged. Broader privacy/physical-latency
acceptance still requires its own evidence; do not infer it from command readiness.

**Implemented:** branch `refactor/screenquicksplit-native` in a separate
worktree contains SwiftPM sources and native bundle tools. The release build and
signed status/quit check passed with both permissions granted. Hardware-free checks
passed:38 session-core,27 app/protocol and42 tooling cases. The native app launches.
The installed hybrid was quit normally for validation; its bundle and original
repository remain available. No installation replacement has occurred.

Implemented renderer changes include publication-epoch gating,
deduplicated observations, event-driven first-frame waits, truthful stream retirement,
off-main diagnostic writes and Instruments signposts. The native shell has semantic
status writes and native AppKit/SwiftUI controls. Initial user activation exposed
AX window inspection/placement failures in Mail/PyCharm; rollback restored desktops.
AX inspection/placement now use a bounded serial executor with stable per-window
identity and accepted-geometry checks; no blocking AX messaging on the main actor.
Final user test logs: Prepare22:39:11UTC, Split22:39:12, subsequent Prepare22:39:58,
Split22:40:00, Release/Quit22:40:08. Another user activation22:41:42–43 and Quit
22:41:51 also succeeded. App/helper are stopped after verification.

The display-role receipt was copied and hash-verified into durable application support
with `tools/display_role.py --migrate-from`; phaseinstalled/originalabsent preserved.
The original receipt and installed override were not modified.

Historical research provenance is Git baseline `fcb6679`. Use `git show` when a
specific mechanism needs provenance; the maintained handbook describes the product,
not an experiment chronology.

## Finder inspection correction and refresh-rate status

On 2026-11-30, signed-helper read-only inspection reproduced Finder returning
AX error -25212 (no value) for AXSubrole on an AXScrollArea in its AXWindows list.
The adapter now checks AXRole before reading window-only attributes. Non-window
elements are skipped; unreadable real windows still fail closed. A second signed
probe passed with four managed windows and zero display mutations.

Verification passed: 47 core, 5 renderer, 7 protocol, 20 app and 56 tooling tests;
architecture/handbook checks, scoped Ruff and signed release build/installation.
The corrected build was installed at `/Applications/ScreenQuickSplit.app` and
launched. Subsequent status reports Split ready with no error; the helper selected
120 Hz without fallback. Physical frame delivery and perceived responsiveness
still require their own evidence.

## Capture timing continuity

The follow-up to commit `199bbc6` preserves the last complete-frame arrival across
diagnostic reporting intervals, including idle-only intervals. Each new stream
starts fresh; interval counters still reset. A regression test covers the boundary.

On 2026-11-30, 48 core, 5 renderer, 7 protocol, 20 app and 56 tooling tests passed,
along with architecture/handbook validation and scoped Ruff. The signed release
build and its status/quit check passed with both permissions granted and no
retained resources. The new app/helper were launched from
`dist/ScreenQuickSplit.app`; status was connected, idle, error-free and toggle-enabled.
Physical frame delivery, input latency and thermal impact remain unmeasured here.

## Measured hybrid baseline

Installed version **0.3.0, build 3** occupies **81,744 KiB allocated** (`du`). Sixteen
read-only samples over approximately 15 seconds showed idle/no retained resources:
UI RSS **138,032 KiB**, helper RSS **59,264 KiB**; status had 16 distinct modification
times. Cumulative CPU moved UI **3.65→3.69 s**, helper **1.28→1.30 s**. This short
sample establishes neither representative energy use nor refactor improvement.
Evidence: ignored `build/refactor-baseline/baseline.json` and `idle-samples.json`.

Final native release contains1,755,376 regular-file bytes versus83,277,162 in the
hybrid bundle by the same byte-counting tool (about97.9% fewer bytes). Native process
samples overlapped user activation/tests, so they are not idle CPU/RSS comparisons.
Do not publish runtime speed or energy improvement from those samples. The native
semantic-only status write behavior is separately covered by a hardware-free test.

Full Instruments profiling is unavailable on this machine's selected CLT installation:
`xcrun xctrace list templates` reports utilitynotfound. Signposts are compiled into
the renderer for later Time Profiler/System Trace/Allocations runs with full Xcode.
