#if CLT_APP_TESTS
@main enum AppTestRunner {
    @MainActor static func main() throws {
        let tests = SessionStoreTests()
        try tests.testColdOnPreparesThenSplitsAndWarmOffUsesFull()
        try tests.testUnverifiedPrepareDoesNotContinueToSplit()
        try tests.testCleanRollbackFaultAllowsExplicitRetryAfterStatus()
        try tests.testPermissionDrivenExitAllowsOneIdleStatusRestart()
        try tests.testUnsupportedProviderExplainsDisabledActivation()
        try tests.testQueuedEnableCancelledByMonitorReplacementOrRemoval()
        try tests.testPrepareReplyMustMatchCapturedMonitor()
        try tests.testTimeoutKeepsMutationOwnedAndLateReplyCannotAutoSplit()
        try tests.testCleanReleaseRestartRequiresQuitAcknowledgementAndObservedExit()
        try tests.testFailedQuitOrMissingAcknowledgementNeverRestartsRenderer()
        try tests.testQuitDuringPrepareCancelsSplitAndWaitsForRendererExit()
        try tests.testPermissionsAreExplicitAndRecheckUsesCleanRestart()
        try tests.testSelectionPersistsAndNewSessionUsesNewDisplayID()
        try tests.testIdenticalIdlePollDoesNotRewriteSemanticDiagnostics()
        try tests.testFaultPreservesRestorationContextAndUnknownFailureIsVisible()
        try tests.testQuitWhileRendererRestartAwaitsExitDoesNotLaunchReplacement()
        try tests.testInstallationCheckIsStatusThenQuitAndReportsExit()
        try tests.testExistingSettingsAndInstanceLockRemainCompatible()
        tests.testLaunchServicesArgumentsRetainHelperIdentityAndPipeDirections()
        try tests.testFIFOReaderCorrelatesFragmentedRepliesBeforeObservedExit()
        print("ScreenQuickSplitApp: 20 hardware-free tests passed")
    }
}
#endif
