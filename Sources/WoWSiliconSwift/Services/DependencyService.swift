import Foundation

enum DependencyInstallStatus: Equatable {
    case unknown
    case missing
    case installed
    case inProgress(String)
    case error(String)

    var text: String {
        switch self {
        case .unknown:
            return "Unknown"
        case .missing:
            return "Not installed"
        case .installed:
            return "Installed"
        case .inProgress(let message):
            return message
        case .error(let message):
            return message
        }
    }
}

enum DependencyServiceError: LocalizedError {
    case wineMissing
    case downloadFailed(String)
    case installFailed(String)
    case verificationFailed
    case monoInstallFailed(String)
    case gitInstallFailed(String)
    case rosettaInstallFailed(String)

    var errorDescription: String? {
        switch self {
        case .wineMissing:
            return "Bundled Wine executable not found. Reinstall WoWSilicon and try again."
        case .downloadFailed(let reason):
            return "Failed to download Microsoft Visual C++ Redistributable: \(reason)"
        case .installFailed(let output):
            return output.isEmpty ? "Failed to install Microsoft Visual C++ Redistributable." : output
        case .verificationFailed:
            return "The installer finished, but the Visual C++ Runtime files were not found in the Wine prefix."
        case .monoInstallFailed(let reason):
            return reason.isEmpty ? "Wine Mono was not installed." : reason
        case .gitInstallFailed(let reason):
            return reason
        case .rosettaInstallFailed(let reason):
            return reason.isEmpty ? "Failed to open the Rosetta 2 installer." : reason
        }
    }
}

enum DependencyService {
    static let rosettaInstallCommand = "/usr/sbin/softwareupdate --install-rosetta"
    private static let visualCppX86RedistURL = URL(string: "https://aka.ms/vs/17/release/vc_redist.x86.exe")!
    private static let visualCppX64RedistURL = URL(string: "https://aka.ms/vs/17/release/vc_redist.x64.exe")!
    private static let requiredX86RuntimeDLLs = [
        "msvcp140.dll",
        "vcruntime140.dll"
    ]
    private static let requiredX64RuntimeDLLs = [
        "msvcp140.dll",
        "vcruntime140.dll",
        "vcruntime140_1.dll"
    ]
    private static let overrideDLLs = [
        "concrt140",
        "msvcp140",
        "msvcp140_1",
        "msvcp140_2",
        "msvcp140_atomic_wait",
        "msvcp140_codecvt_ids",
        "vcamp140",
        "vccorlib140",
        "vcomp140",
        "vcruntime140",
        "vcruntime140_1"
    ]

    static func isRosettaInstalled() -> Bool {
        guard let result = try? ProcessRunner.run(
            executablePath: "/usr/bin/arch",
            arguments: ["-x86_64", "/usr/bin/true"],
            timeout: 30
        ) else {
            return false
        }
        return rosettaProbeIndicatesInstalled(exitCode: result.exitCode)
    }

    static func rosettaProbeIndicatesInstalled(exitCode: Int32) -> Bool {
        exitCode == 0
    }

    static func installRosetta() throws {
        let script = """
        tell application "Terminal"
            do script "\(rosettaInstallCommand)"
            activate
        end tell
        """

        let result: ProcessRunResult
        do {
            result = try ProcessRunner.run(
                executablePath: "/usr/bin/osascript",
                arguments: ["-e", script],
                timeout: 30
            )
        } catch {
            throw DependencyServiceError.rosettaInstallFailed(error.localizedDescription)
        }

        guard result.exitCode == 0 else {
            throw DependencyServiceError.rosettaInstallFailed(result.combinedOutput)
        }
    }

    static func isGitInstalled() -> Bool {
        guard let gitURL = gitExecutableURL() else { return false }
        guard let result = try? ProcessRunner.run(
            executablePath: gitURL.path,
            arguments: ["--version"],
            timeout: 30
        ) else {
            return false
        }
        return result.exitCode == 0
    }

    static func gitExecutableURL() -> URL? {
        let standaloneCandidates = [
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
            "/usr/local/git/bin/git"
        ]

        if let path = standaloneCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }

        if commandLineToolsInstalled(), FileManager.default.isExecutableFile(atPath: "/usr/bin/git") {
            return URL(fileURLWithPath: "/usr/bin/git")
        }

        return nil
    }

    static func installGit() throws {
        let result: ProcessRunResult
        do {
            result = try ProcessRunner.run(
                executablePath: "/usr/bin/xcode-select",
                arguments: ["--install"],
                timeout: 30
            )
        } catch {
            throw DependencyServiceError.gitInstallFailed("Failed to open Apple's Git installer: \(error.localizedDescription)")
        }

        if result.exitCode != 0 {
            let output = result.combinedOutput
            if output.localizedCaseInsensitiveContains("already installed") || isGitInstalled() {
                return
            }
            throw DependencyServiceError.gitInstallFailed(output.isEmpty ? "Failed to open Apple's Git installer." : output)
        }
    }

    static func isVisualCppRuntimeInstalled() -> Bool {
        let prefixURL = WineRegistrySupport.winePrefixURL()
        let syswow64URL = prefixURL.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        let system32URL = prefixURL.appendingPathComponent("drive_c/windows/system32", isDirectory: true)

        let hasX86Runtime = requiredX86RuntimeDLLs.allSatisfy { dll in
            FileManager.default.fileExists(atPath: syswow64URL.appendingPathComponent(dll).path)
        }
        let needsX64Runtime = isWin64Prefix(prefixURL: prefixURL)
        let hasX64Runtime = requiredX64RuntimeDLLs.allSatisfy { dll in
            FileManager.default.fileExists(atPath: system32URL.appendingPathComponent(dll).path)
        }

        return hasX86Runtime && (!needsX64Runtime || hasX64Runtime) && hasVisualCppOverrides()
    }

    static func installVisualCppRuntime(customVariables: String = "") throws {
        guard let wineExecutable = WineRegistrySupport.wineExecutablePath() else {
            throw DependencyServiceError.wineMissing
        }

        let prefixURL = WineRegistrySupport.winePrefixURL()
        try FileManager.default.createDirectory(at: prefixURL, withIntermediateDirectories: true)

        try withVisualCppTemporaryDirectory { directory in
            try installVisualCppRuntime(
                prefixURL: prefixURL,
                wineExecutable: wineExecutable,
                customVariables: customVariables,
                directory: directory
            )
        }
    }

    static func withVisualCppTemporaryDirectory<T>(_ operation: (URL) throws -> T) throws -> T {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("WoWSilicon-VisualCpp-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? fileManager.removeItem(at: directory) }
        return try operation(directory)
    }

    private static func installVisualCppRuntime(
        prefixURL: URL,
        wineExecutable: String,
        customVariables: String,
        directory: URL
    ) throws {
        try applyVisualCppOverrides(
            prefixURL: prefixURL,
            wineExecutable: wineExecutable,
            customVariables: customVariables,
            directory: directory
        )

        let x86InstallerURL = try downloadVisualCppRedistributable(
            from: visualCppX86RedistURL,
            to: directory.appendingPathComponent("vc_redist.x86.exe")
        )
        try runInstaller(
            installerURL: x86InstallerURL,
            prefixURL: prefixURL,
            wineExecutable: wineExecutable,
            customVariables: customVariables
        )

        if isWin64Prefix(prefixURL: prefixURL) {
            let x64InstallerURL = try downloadVisualCppRedistributable(
                from: visualCppX64RedistURL,
                to: directory.appendingPathComponent("vc_redist.x64.exe")
            )
            try runInstaller(
                installerURL: x64InstallerURL,
                prefixURL: prefixURL,
                wineExecutable: wineExecutable,
                customVariables: customVariables
            )
        }

        guard waitForVisualCppRuntimeInstalled() else {
            throw DependencyServiceError.verificationFailed
        }
    }

    static func isWineMonoInstalled() -> Bool {
        let monoRootURL = WineRegistrySupport.winePrefixURL()
            .appendingPathComponent("drive_c/windows/mono", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: monoRootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }

        return enumerator.contains { item in
            guard let url = item as? URL else { return false }
            return url.lastPathComponent.caseInsensitiveCompare("mscorlib.dll") == .orderedSame
        }
    }

    static func installWineMono(customVariables: String = "") throws {
        guard let wineExecutable = WineRegistrySupport.wineExecutablePath() else {
            throw DependencyServiceError.wineMissing
        }

        let prefixURL = WineRegistrySupport.winePrefixURL()
        try FileManager.default.createDirectory(at: prefixURL, withIntermediateDirectories: true)

        var environment = WineRegistrySupport.makeWineEnvironment(
            prefixURL: prefixURL,
            wineExecutable: wineExecutable,
            customVariables: customVariables
        )
        environment["WINEDLLOVERRIDES"] = "winemenubuilder.exe=d;mshtml=d"

        let result: ProcessRunResult
        do {
            result = try ProcessRunner.run(
                executablePath: wineExecutable,
                arguments: ["wineboot", "--update"],
                environment: environment,
                timeout: 600
            )
        } catch {
            throw DependencyServiceError.monoInstallFailed(error.localizedDescription)
        }

        guard result.exitCode == 0 else {
            throw DependencyServiceError.monoInstallFailed(result.combinedOutput)
        }
        guard isWineMonoInstalled() else {
            throw DependencyServiceError.monoInstallFailed("The Wine Mono installer closed without installing Wine Mono.")
        }
    }

    private static func downloadVisualCppRedistributable(from sourceURL: URL, to destination: URL) throws -> URL {
        do {
            let data = try Data(contentsOf: sourceURL)
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            throw DependencyServiceError.downloadFailed(error.localizedDescription)
        }
    }

    private static func runInstaller(
        installerURL: URL,
        prefixURL: URL,
        wineExecutable: String,
        customVariables: String
    ) throws {
        var environment = WineRegistrySupport.makeWineEnvironment(
            prefixURL: prefixURL,
            wineExecutable: wineExecutable,
            customVariables: customVariables
        )
        environment["WINEDLLOVERRIDES"] = "winemenubuilder.exe=d;mscoree=d;mshtml=d"

        let result: ProcessRunResult
        do {
            result = try ProcessRunner.run(
                executablePath: wineExecutable,
                arguments: [installerURL.path, "/install", "/quiet", "/norestart"],
                environment: environment,
                timeout: 300
            )
        } catch {
            throw DependencyServiceError.installFailed(error.localizedDescription)
        }

        guard result.exitCode == 0 else {
            throw DependencyServiceError.installFailed(result.combinedOutput)
        }
    }

    private static func applyVisualCppOverrides(
        prefixURL: URL,
        wineExecutable: String,
        customVariables: String,
        directory: URL
    ) throws {
        let regURL = directory
            .appendingPathComponent("wowsilicon-vcrun2022-overrides.reg", isDirectory: false)
        let overrideLines = overrideDLLs
            .map { #""*\#($0)"="native,builtin""# }
            .joined(separator: "\n")
        let regContent = """
        Windows Registry Editor Version 5.00

        [HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides]
        \(overrideLines)
        """

        try regContent.write(to: regURL, atomically: true, encoding: .unicode)

        let result: ProcessRunResult
        do {
            result = try ProcessRunner.run(
                executablePath: wineExecutable,
                arguments: ["regedit", regURL.path],
                environment: WineRegistrySupport.makeWineEnvironment(
                    prefixURL: prefixURL,
                    wineExecutable: wineExecutable,
                    customVariables: customVariables
                ),
                timeout: 30
            )
        } catch {
            throw DependencyServiceError.installFailed(error.localizedDescription)
        }

        guard result.exitCode == 0 else {
            throw DependencyServiceError.installFailed(result.combinedOutput)
        }
    }

    private static func isWin64Prefix(prefixURL: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: prefixURL.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true).path
        )
    }

    private static func hasVisualCppOverrides() -> Bool {
        guard let content = try? String(contentsOf: WineRegistrySupport.userRegURL(), encoding: .utf8) else {
            return false
        }

        return overrideDLLs.allSatisfy { dll in
            content.contains(#""*\#(dll)"="native,builtin""#)
        }
    }

    private static func waitForVisualCppRuntimeInstalled(timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if isVisualCppRuntimeInstalled() {
                return true
            }
            Thread.sleep(forTimeInterval: 1)
        } while Date() < deadline

        return isVisualCppRuntimeInstalled()
    }

    private static func commandLineToolsInstalled() -> Bool {
        guard let result = try? ProcessRunner.run(
            executablePath: "/usr/bin/xcode-select",
            arguments: ["-p"],
            timeout: 10
        ) else {
            return false
        }
        return result.exitCode == 0
    }
}
