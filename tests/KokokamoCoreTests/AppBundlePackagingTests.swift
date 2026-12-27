import Foundation
import XCTest

final class AppBundlePackagingTests: XCTestCase {
    private struct ProcessOutput {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // KokokamoCoreTests
            .deletingLastPathComponent() // tests
            .deletingLastPathComponent() // repo root
    }

    private func makeTemporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kokokamo-packaging-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeStubExecutable(in directory: URL) throws -> URL {
        let stubURL = directory.appendingPathComponent("KokokamoStub")
        let systemTrue = URL(fileURLWithPath: "/usr/bin/true")
        if FileManager.default.isExecutableFile(atPath: systemTrue.path) {
            try FileManager.default.copyItem(at: systemTrue, to: stubURL)
        } else {
            try "#!/bin/sh\nexit 0\n".write(to: stubURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stubURL.path)
        }
        return stubURL
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        currentDirectory: URL? = nil
    ) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()

        group.enter()
        DispatchQueue.global().async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global().async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return ProcessOutput(
            status: process.terminationStatus,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }

    func testBuildAppScriptAssemblesValidBundleWithRequiredInfoPlistKeys() throws {
        let root = repoRootURL()
        let scriptURL = root.appendingPathComponent("scripts/build-app.sh")
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: scriptURL.path),
            "scripts/build-app.sh must exist and be executable"
        )

        let tempDir = try makeTemporaryDirectory()
        let stubBinary = try makeStubExecutable(in: tempDir)
        let appURL = tempDir.appendingPathComponent("kokokamo.app", isDirectory: true)

        let result = try runProcess(
            executable: scriptURL.path,
            arguments: [
                "--binary", stubBinary.path,
                "--output", appURL.path,
                "--bundle-id", "com.kokokamo.test",
                "--version", "0.2.3",
                "--build-number", "42",
                "--sign-identity", "-",
            ],
            currentDirectory: root
        )

        XCTAssertEqual(result.status, 0, "build-app.sh failed: \(result.stderr)\n\(result.stdout)")

        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let plistData = try Data(contentsOf: infoPlistURL)
        let plistObject = try PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        )
        let plist = try XCTUnwrap(plistObject as? [String: Any])

        XCTAssertEqual(plist["CFBundleDevelopmentRegion"] as? String, "ja")
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "kokokamo")
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "KokokamoApp")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.kokokamo.test")
        XCTAssertEqual(plist["CFBundleInfoDictionaryVersion"] as? String, "6.0")
        XCTAssertEqual(plist["CFBundleName"] as? String, "kokokamo")
        XCTAssertEqual(plist["CFBundlePackageType"] as? String, "APPL")
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "0.2.3")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "42")
        XCTAssertEqual(plist["LSMinimumSystemVersion"] as? String, "14.0")
        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)
        XCTAssertEqual(plist["NSHighResolutionCapable"] as? Bool, true)
        XCTAssertEqual(plist["NSPrincipalClass"] as? String, "NSApplication")

        let cameraDescription = try XCTUnwrap(plist["NSCameraUsageDescription"] as? String)
        XCTAssertFalse(cameraDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let executableURL = appURL.appendingPathComponent("Contents/MacOS/KokokamoApp")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executableURL.path))

        let pkgInfo = try String(
            contentsOf: appURL.appendingPathComponent("Contents/PkgInfo"),
            encoding: .utf8
        )
        XCTAssertEqual(pkgInfo, "APPL????")

        let verifyResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--strict", appURL.path]
        )
        XCTAssertEqual(verifyResult.status, 0, "codesign verify failed: \(verifyResult.stderr)")
    }

    func testBuildAppScriptReplacesExistingBundleAndNormalizesTrailingSlash() throws {
        let root = repoRootURL()
        let scriptURL = root.appendingPathComponent("scripts/build-app.sh")
        let tempDir = try makeTemporaryDirectory()
        let stubBinary = try makeStubExecutable(in: tempDir)
        let appURL = tempDir.appendingPathComponent("kokokamo.app", isDirectory: true)

        let firstRun = try runProcess(
            executable: scriptURL.path,
            arguments: [
                "--binary", stubBinary.path,
                "--no-sign",
                "--output", appURL.path + "/",
            ],
            currentDirectory: root
        )
        XCTAssertEqual(firstRun.status, 0, "first run failed: \(firstRun.stderr)")

        let staleMarker = appURL.appendingPathComponent("Contents/Resources/stale.txt")
        try "stale".write(to: staleMarker, atomically: true, encoding: .utf8)
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleMarker.path))

        let secondRun = try runProcess(
            executable: scriptURL.path,
            arguments: [
                "--binary", stubBinary.path,
                "--no-sign",
                "--output", appURL.path,
            ],
            currentDirectory: root
        )
        XCTAssertEqual(secondRun.status, 0, "second run failed: \(secondRun.stderr)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleMarker.path))
    }

    func testBuildAppScriptRejectsNonAppOutputPathWithoutDeletingExistingDirectory() throws {
        let root = repoRootURL()
        let scriptURL = root.appendingPathComponent("scripts/build-app.sh")
        let tempDir = try makeTemporaryDirectory()
        let stubBinary = try makeStubExecutable(in: tempDir)
        let nonAppDir = tempDir.appendingPathComponent("not-an-app", isDirectory: true)
        try FileManager.default.createDirectory(at: nonAppDir, withIntermediateDirectories: true)
        let keepFile = nonAppDir.appendingPathComponent("keep.txt")
        try "preserve".write(to: keepFile, atomically: true, encoding: .utf8)

        let result = try runProcess(
            executable: scriptURL.path,
            arguments: [
                "--binary", stubBinary.path,
                "--no-sign",
                "--output", nonAppDir.path,
            ],
            currentDirectory: root
        )

        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepFile.path))
    }

    func testBuildAppScriptEscapesXMLSpecialCharactersInInfoPlist() throws {
        let root = repoRootURL()
        let scriptURL = root.appendingPathComponent("scripts/build-app.sh")
        let tempDir = try makeTemporaryDirectory()
        let stubBinary = try makeStubExecutable(in: tempDir)
        let appURL = tempDir.appendingPathComponent("kokokamo.app", isDirectory: true)

        let result = try runProcess(
            executable: scriptURL.path,
            arguments: [
                "--binary", stubBinary.path,
                "--no-sign",
                "--output", appURL.path,
                "--version", "0.1.0&<dev>\"'",
            ],
            currentDirectory: root
        )
        XCTAssertEqual(result.status, 0, "build-app.sh failed: \(result.stderr)")

        let plistData = try Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))
        let plist = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "0.1.0&<dev>\"'")
    }

    func testBuildAppScriptRejectsOptionNameAsOptionValue() throws {
        let root = repoRootURL()
        let scriptURL = root.appendingPathComponent("scripts/build-app.sh")
        let tempDir = try makeTemporaryDirectory()
        let stubBinary = try makeStubExecutable(in: tempDir)
        let appURL = tempDir.appendingPathComponent("kokokamo.app", isDirectory: true)

        for flag in ["--bundle-id", "--version", "--build-number"] {
            let result = try runProcess(
                executable: scriptURL.path,
                arguments: [
                    "--binary", stubBinary.path,
                    "--output", appURL.path,
                    flag, "--no-sign",
                ],
                currentDirectory: root
            )
            XCTAssertNotEqual(result.status, 0, "\(flag) accepted an option name as its value")
            XCTAssertFalse(FileManager.default.fileExists(atPath: appURL.path))
        }
    }

    func testBuildAppScriptRestoresExistingBundleWhenReplacementFails() throws {
        let root = repoRootURL()
        let scriptURL = root.appendingPathComponent("scripts/build-app.sh")
        let tempDir = try makeTemporaryDirectory()
        let stubBinary = try makeStubExecutable(in: tempDir)
        let outputDir = tempDir.appendingPathComponent("out", isDirectory: true)
        let appURL = outputDir.appendingPathComponent("kokokamo.app", isDirectory: true)
        let marker = appURL.appendingPathComponent("previous.txt")
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        try "previous".write(to: marker, atomically: true, encoding: .utf8)

        // Shadow `mv` so that only moving the staged bundle into place fails.
        let shimDir = tempDir.appendingPathComponent("shim", isDirectory: true)
        try FileManager.default.createDirectory(at: shimDir, withIntermediateDirectories: true)
        let shim = shimDir.appendingPathComponent("mv")
        try """
        #!/bin/sh
        case "$1" in *.kokokamo-bundle.*) exit 1 ;; esac
        exec /bin/mv "$@"

        """.write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)

        let result = try runProcess(
            executable: "/usr/bin/env",
            arguments: [
                "PATH=\(shimDir.path):/usr/bin:/bin",
                scriptURL.path,
                "--binary", stubBinary.path,
                "--no-sign",
                "--output", appURL.path,
            ],
            currentDirectory: root
        )

        XCTAssertNotEqual(result.status, 0)
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "previous")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: outputDir.path),
            ["kokokamo.app"]
        )
    }

    func testLicenseAndReadmeCoverRequiredDistributionAndPermissionGuidance() throws {
        let root = repoRootURL()

        let license = try String(
            contentsOf: root.appendingPathComponent("LICENSE"),
            encoding: .utf8
        )
        XCTAssertTrue(license.contains("MIT License"))
        XCTAssertTrue(license.contains("Permission is hereby granted, free of charge"))

        let readme = try String(
            contentsOf: root.appendingPathComponent("README.md"),
            encoding: .utf8
        )
        XCTAssertTrue(readme.contains("macOS 14"))
        XCTAssertTrue(readme.contains("scripts/build-app.sh"))
        XCTAssertTrue(readme.contains("CDHash"))
        XCTAssertTrue(readme.contains("codesign"))
        XCTAssertTrue(readme.contains("カメラ"))
        XCTAssertTrue(readme.contains("アクセシビリティ"))
        XCTAssertTrue(readme.contains("LICENSE"))
    }
}
