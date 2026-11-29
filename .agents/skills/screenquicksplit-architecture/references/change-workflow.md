# Feature workflow and harness use

## Standard change loop

1. Read context and this architecture skill. Inspect the nearest implementation and
   tests; describe the feature's owning module and its observable behavior.
2. Identify state/contract changes and failure, cancellation, timeout and cleanup
   behavior. Decide which tests establish those properties before adding UI.
3. Implement the smallest coherent core/contract change, required adapter, shared
   application projection and thin entrypoint. Do not create unused future layers.
4. Test the failure boundary and normal path. New public behavior needs appropriate
   coverage; cosmetic text/layout edits need proportionate checks, not mock tests
   that only restate the implementation.
5. Run checks below. Distinguish tests/builds from authorized live operations.
6. Report changed responsibilities, checks actually run, compatibility impact and
   acceptance still pending. Update current references only when behavior changed.

## Example: add a persisted user preference

For a preference affecting presentation (for example, a supported default layout):

- Define its semantics and validation in the appropriate core/contract model.
- Extend settings with a backward-compatible default; preserve existing values.
- Add one action to the application store. Main window and menu consume the same
  state; neither reads files or changes display configuration directly.
- If the renderer needs the preference, extend the typed command deliberately and
  verify old/missing values. Keep existing in-flight operation ownership intact.
- Apply it in the topology policy/adapter only at the documented operation boundary.
- Test decoding/default migration, invalid input, pending-command cancellation and
  any affected layout policy. An explicit hardware test verifies panel behavior.

This is a placement example, not authorization to implement that feature now.
For a transport fix, keep the change in protocol/client/supervision and test fragmented,
stale and late responses; do not make views compensate for invalid wire data.

## Required check selection

| Change | Checks |
|---|---|
| Skills/instructions | Handbook validator; relevant architecture checker tests |
| Source layout, targets, identities | Architecture checker, scoped tests, native build/signature validation |
| Protocol/state/lifecycle | Protocol/core/app tests, negative or failure-injection case |
| UI actions | Store tests plus authorized UI/accessibility observation as relevant |
| Capture/AX/topology | Core/lifecycle tests, build, authorized display/recovery/privacy checks |
| Build/install/setup | Tooling tests, signed bundle check; install/system changes explicitly authorized |

```sh
python3 -B .agents/skills/screenquicksplit-architecture/scripts/check_architecture.py
python3 -B .agents/skills/screenquicksplit-development/scripts/validate_repository.py
uv run python tools/test.py
uv run ruff check tools tests/tooling .agents/skills/*/scripts
```

Run only applicable checks; a documentation change does not require rebuilding or
launching the display helper. The test runner performs the architecture/handbook
checks before its native/tooling suites. See
[validation gates](../../screenquicksplit-development/references/validation.md) for
physical acceptance and measurement limits. Say why any required check is blocked;
do not silently omit it or call a static check a full compliance proof.

## Shared/company harness and repo-specific rules

This skill is the repo-specific architectural contract. A company-wide harness can
provide general naming, review, approved tooling and dependency rules; repositories
add their platform/product constraints. If such a baseline is introduced, pin its
version and review updates rather than automatically pulling mutable instructions.
No company service, policy or sync integration is assumed to exist here.

Document an architectural exception with its reason, affected boundary, alternatives,
validation and removal condition when temporary. Put durable decisions in the relevant
reference, not a growing root AGENTS file. Never relax compatibility/cleanup checks
solely to obtain a passing test. Keep `AGENTS.md` as the short router to these rules.

The harness guides different agents toward the same constraints; it does not guarantee
identical output or eliminate developer review of contracts, core policy and tests.
