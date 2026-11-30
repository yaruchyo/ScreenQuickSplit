# Validation gates

The [target architecture](../../screenquicksplit-architecture/SKILL.md) defines the
rules for new code. `tools/test.py` first runs its module/import/identity checks and
the handbook validator; these are structural checks, not proof of concurrency or
physical-output correctness.

Run `uv run python tools/test.py` for native plus tooling tests, or
`python3 -B tools/test.py --native-only`. Full Xcode uses `swift test`; CLT lacks
XCTest, so checked assertion runners execute the same test methods without fetching
a testing library. Both modes are hardware-free. Do not substitute a binary build
for these behavioral checks.

Keep checks proportional to the change:

1. **Static/build:** documentation links/frontmatter; manifest and both products;
   bundle IDs/names, signer and packaged paths; scoped Python tooling tests/Ruff.
2. **Hardware-free core:** typed protocol errors, stale generations, rapid toggles,
   partial Prepare rollback, unknown readbacks, cleanup retry and reconnect remaining idle.
3. **Installed status-only:** shared lock, LaunchServices helper, effective permission
   flags and clean exit with no retained resources.
4. **Authorized live:** Full→Split→Full, exact desktop counts, calibrated 2560/880
   pixels, native arrangement, window recovery, quiet input and clean quit.
5. **Lifecycle/privacy/performance:** Control Center handoff, unplug during Prepare
   and Split, wake/helper loss, explicit re-enable, full-display meeting share,
   carrier concealment and measured end-to-end warm latency.

Capture the build identity and result for each applicable gate. Fake backends,
submitted frames and request/reply latency cannot establish physical panel acceptance.
Do not transfer the hybrid app's pass status to the native refactor.

## Read-only window inspection

With the application and helper closed, launch the signed nested helper through
LaunchServices with `--args --check-windows` (use `open -W -n -g` and an output file).
It acquires the existing helper lock, requires existing Accessibility/Screen
Recording grants, runs the same bounded inspection as Prepare and exits. It
creates no virtual displays and moves no windows. Output includes success/failure,
managed-window count on success and `output_mutations: 0`.

Failures write `window-inspection-failed` to the existing bounded `helper.jsonl`:
application/PID, attribute name, AX error code, attempt and remaining budget.
Attribute values, window titles and captured contents are excluded. Finder may
include AXScrollArea in AXWindows; classify by readable AXRole before requiring
AXSubrole. Missing role or unreadable real-window attributes remain failures.
The hardware-free renderer suite exercises this adapter boundary.
