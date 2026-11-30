import AppKit
import ScreenQuickSplitProtocol

@main
enum ScreenQuickSplitMain {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--version"] {
            print("\(ProductIdentity.name) \(ProductIdentity.version) (\(ProductIdentity.build))")
            return
        }
        if arguments == ["--help"] || arguments == ["-h"] {
            print("""
            \(ProductIdentity.name) — native macOS menu-bar application
            Usage: ScreenQuickSplit [--version | --check-installation | --help]
              --check-installation  Launch the bundled renderer, read status, then quit.
                                    Does not prepare or change the display topology.
            """)
            return
        }
        guard arguments.isEmpty || arguments == ["--check-installation"] else {
            FileHandle.standardError.write(Data("Unknown argument. Use --help.\n".utf8)); exit(2)
        }
        do {
            let directory = try FileSettings.applicationDirectory()
            let lock = try InstanceLock(directory: directory)
            let client = FIFOClient(helperBundle: HelperLocation.bundled(), stateDirectory: directory)
            if arguments == ["--check-installation"] {
                let check = InstallationCheck(client: client, helper: HelperLocation.bundled())
                let result = check.run()
                withExtendedLifetime(lock) {}
                exit(result)
            }
            let app = NSApplication.shared
            let store = SessionStore(client: client, persistence: FileSettings(directory: directory),
                                     diagnostics: FileStatusDiagnostics(directory: directory))
            let delegate = ApplicationDelegate(store: store, instanceLock: lock)
            app.delegate = delegate
            app.run()
            withExtendedLifetime(delegate) {}
        } catch {
            if arguments == ["--check-installation"] {
                InstallationCheck.printFailure(error.localizedDescription)
            } else {
                FileHandle.standardError.write(Data("\(ProductIdentity.name): \(error.localizedDescription)\n".utf8))
                if let running = NSRunningApplication.runningApplications(withBundleIdentifier: ProductIdentity.applicationID)
                    .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
                    running.activate(options: [.activateAllWindows])
                }
            }
            exit(1)
        }
    }
}
