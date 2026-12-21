# Display performance benchmarks

## Matched runs

Compare a candidate against the last accepted signed build. Separately measure
native performance with the virtual session released and the physical monitor
running the same workload. A retained virtual Full workspace is not a native
baseline. Record logical and backing sizes, display roles, refresh, macOS build,
connection, workload, brightness, power source, thermal state and significant
background jobs. Report any differences in geometry or scaling.

- Start with two valid runs per variant in A–B–B–A order. For a performance
  decision use at least five matched pairs, balancing order across sessions.
  Repeat inconclusive blocks. After a service restart, repeat **both** sides.
  Sweeps within a session are repeated measurements, not independent trials.
- Use a truly static slide, Presentation motion with Private static, then motion
  on both panes. Distinguish idle pointer from idle pixels. For the Dell use
  3440×1440 output and 2560+880×1440 workspaces at 120 Hz. Preserve user settings.
- For post-idle behavior use four identical 4.4 s horizontal sweeps with a 15 s
  pause between sweeps 2 and 3 and short matched gaps otherwise. Record edge
  contact, reveal and first motion. Compare 1/3 against 2/4 separately. Confirm
  visible magnification each time. Count delays during reveal too. Use constant
  speed, record actual input times, and repeat without Accessibility polling.
  Include ordinary scrolling, dragging and Mission Control for user validation.

## Required measurements

Report each applicable item or explain why unavailable. Use synchronized monotonic
and wall-clock anchors. Run `python3 -B tools/performance_trace.py --help` for
[trace options](../../../../tools/performance_trace.py). The tracer is passive;
it does not drive a benchmark. Record probe settings and overhead. `--system-load`
reports an undocumented MacBook load estimate on noncharging AC; check sample
coverage and keep brightness fixed. Use `--power` for separate CPU/GPU estimates
when authorized. Neither sensor establishes panel latency or temperature.

| Area | Report per run |
|---|---|
| Interaction | p95/p99/max delay in ms, slow count and denominator, blocked ms per sweep, actual pointer deviations and recorded motion. Label AX and pixel thresholds as proxies. |
| Capture | Width, display ID, complete and idle rates, timestamp coverage, callback gaps and delivery vs layer submission. Missing data is unknown. Idle gaps can be healthy. |
| Resources | CPU (% of one core), process RSS (MiB), load averages, GPU utilization, CPU/GPU watts when authorized, energy over matched durations and thermal warnings. RSS can include shared memory; GPU watts exclude panel power. |
| Delivery | Display identity, resolution, cadence, moving markers, missed frames and text quality on each workspace. |

Example targets: ≤10% additional sustained CPU+GPU power versus matched native
operation and no perceptible post-idle stall. For AX-enabled trials separately
target <0.5% of polls over 25 ms and p99 ≤10 ms. Establish thresholds before the
trial. Callbacks cannot establish physical scanout or visible responsiveness.
Validate heat and power claims over 30–60 minutes and use high-speed external
footage for panel delay.

## Privacy

Use distinctive synthetic markers on each workspace, check the share border and
verify actual moving frames in the recording and on a separate receiver. A wrong
source, mixed frame or Private marker fails the privacy test. Stop on exposure.
A local marker check alone leaves remote privacy unverified. For transition tests
use only a separately authorized synthetic meeting. Stop ordinary sharing and
recording before any layout change, then verify the source again. Follow the
[display recovery rules](../../screenquicksplit-macos/SKILL.md).
