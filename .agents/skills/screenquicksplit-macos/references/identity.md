# Identity and persistent setup

Preserve these values across packaging/refactoring:

| Item | Required value |
|---|---|
| Product / outer bundle ID | ScreenQuickSplit / `local.dellquicksplit.app` |
| Helper executable, process, window owner | `DQSComposeV1` |
| Helper CFBundleName and CFBundleDisplayName | `DQSComposeV1` |
| Helper bundle ID | `local.dellquicksplit.legacy-session` |
| Keychain certificate fingerprint | `839FA71931002EFA19D1E32101CE61C1590178D9` |

Keep `~/Library/Application Support/DellQuickSplit/`, including `instance.lock`,
`helper.lock`, `settings.json` and `signing.json`. Development and installed copies
must share ownership exclusion. The private signing key remains in the user's
Keychain; never silently replace it or fall back to ad-hoc signing. Both designated
requirements bind bundle identifier plus certificate. Stable identity supports
permission continuity but does not grant Accessibility/Screen Recording.

Preserve the installed TV-role override:
`/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-10ac/DisplayProductID-a243`.

The durable receipt destination is
`~/Library/Application Support/DellQuickSplit/setup/display-role`, migrated from
the original checkout's `build/experiments/display-role`. The receipt was copied and
hash-verified during this refactor; the original remains intact. `tools/display_role.py` owns
the maintained setup workflow. No firmware, override or permission reset is part of
ordinary source cleanup.
