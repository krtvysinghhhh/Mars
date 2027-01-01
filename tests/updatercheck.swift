#if MARS_UPDATER_TEST
import CryptoKit
import Foundation

@main
struct UpdaterCheckMain {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 5 else {
            fputs("Usage: updater-check <base-url> <public-key-b64> <signed-zip-path> <fake-caskroom-root>\n", stderr)
            exit(2)
        }
        let baseURL = args[1]
        let pubKey = args[2]
        let signedZipPath = args[3]
        let fakeCaskroom = args[4]

        func assertTrue(_ cond: Bool, _ msg: String) {
            if !cond {
                fputs("FAIL: \(msg)\n", stderr)
                exit(1)
            }
            print("PASS: \(msg)")
        }

        // 1. Version, build, and minimum OS checks
        assertTrue(
            MarsSemVer.isNewer(candidateVersion: "0.4.0", candidateBuild: 420, currentVersion: "0.3.1", currentBuild: 310),
            "SemVer identifies 0.4.0 > 0.3.1"
        )
        assertTrue(
            !MarsSemVer.isNewer(candidateVersion: "0.3.1", candidateBuild: 310, currentVersion: "0.3.1", currentBuild: 310),
            "SemVer rejects same version/build"
        )
        assertTrue(
            !MarsSemVer.isNewer(candidateVersion: "0.3.0", candidateBuild: 999, currentVersion: "0.3.1", currentBuild: 310),
            "SemVer rejects downgrade"
        )
        assertTrue(!MarsSemVer.satisfiesMinimumOS("99.0"), "Minimum OS rejects macOS 99.0")
        assertTrue(MarsSemVer.satisfiesMinimumOS("13.0"), "Minimum OS accepts macOS 13.0+")

        // 2. HTTPS transport & zip traversal security checks
        do {
            try UpdateSignatureVerifier.validateTransport(URL(string: "http://example.com/appcast.xml")!, allowLoopbackHTTP: false)
            assertTrue(false, "Should reject non-HTTPS remote URL")
        } catch let err as UpdateVerificationError {
            assertTrue(err == .insecureTransport, "Rejects non-HTTPS remote feed URL")
        } catch {
            assertTrue(false, "Unexpected transport error: \(error)")
        }

        do {
            try UpdateSignatureVerifier.validateArchiveEntries(["Mars.app/Contents/Info.plist", "../evil.sh"])
            assertTrue(false, "Should reject zip path traversal")
        } catch let err as UpdateVerificationError {
            if case .unsafeArchiveEntry = err {
                assertTrue(true, "Rejects zip path traversal entry")
            } else {
                assertTrue(false, "Unexpected zip error: \(err)")
            }
        } catch {
            assertTrue(false, "Unexpected error: \(error)")
        }

        // 3. Up-to-date hides sidebar indicator
        let upToDateMgr = await MainActor.run {
            SoftwareUpdateManager(
                installSource: .directDownload,
                currentVersion: "0.4.0",
                currentBuild: 420,
                feedURL: URL(string: "\(baseURL)/appcast-valid.xml")!,
                publicEDKey: pubKey,
                allowLoopbackHTTP: true
            )
        }
        await upToDateMgr.checkForUpdates(userInitiated: true)
        let upToDateState = await MainActor.run { (upToDateMgr.state, upToDateMgr.shouldShowSidebarIndicator) }
        assertTrue(upToDateState.0 == .upToDate, "Current version reports upToDate")
        assertTrue(!upToDateState.1, "Sidebar indicator hidden when up to date")

        // 4. Newer release surfaces indicator, persists pending version, and dismiss hides current only
        let mgr = await MainActor.run {
            let m = SoftwareUpdateManager(
                installSource: .directDownload,
                currentVersion: "0.3.1",
                currentBuild: 310,
                feedURL: URL(string: "\(baseURL)/appcast-valid.xml")!,
                publicEDKey: pubKey,
                allowLoopbackHTTP: true
            )
            m.dismissedVersion = ""
            return m
        }
        await mgr.checkForUpdates(userInitiated: true)
        let discovered = await MainActor.run { (mgr.availableRelease, mgr.shouldShowSidebarIndicator, mgr.pendingVersion) }
        assertTrue(discovered.0?.shortVersion == "0.4.0", "Discovered newer release 0.4.0")
        assertTrue(discovered.1, "Sidebar indicator visible when newer release exists")
        assertTrue(discovered.2 == "0.4.0", "Pending update version persisted across launches")

        await MainActor.run { mgr.dismissCurrentUpdate() }
        let hiddenAfterDismiss = await MainActor.run { !mgr.shouldShowSidebarIndicator }
        assertTrue(hiddenAfterDismiss, "Dismissing 0.4.0 hides indicator for 0.4.0")

        // 5. Real EdDSA + SHA-256 verification succeeds for valid archive and rejects tampered signature
        guard let rel = discovered.0 else { exit(1) }
        do {
            try UpdateSignatureVerifier.verifyArchive(
                fileURL: URL(fileURLWithPath: signedZipPath),
                edSignatureBase64: rel.edSignature,
                publicKeyBase64: pubKey,
                expectedSHA256: rel.sha256
            )
            assertTrue(true, "Valid EdDSA + SHA-256 signature verified against real zip archive")
        } catch {
            assertTrue(false, "Valid archive verification failed: \(error)")
        }

        let badSigMgr = await MainActor.run {
            SoftwareUpdateManager(
                installSource: .directDownload,
                currentVersion: "0.3.1",
                currentBuild: 310,
                feedURL: URL(string: "\(baseURL)/appcast-badsig.xml")!,
                publicEDKey: pubKey,
                allowLoopbackHTTP: true
            )
        }
        await badSigMgr.checkForUpdates(userInitiated: true)
        if let badRel = await MainActor.run(body: { badSigMgr.availableRelease }) {
            do {
                try UpdateSignatureVerifier.verifyArchive(
                    fileURL: URL(fileURLWithPath: signedZipPath),
                    edSignatureBase64: badRel.edSignature,
                    publicKeyBase64: pubKey,
                    expectedSHA256: badRel.sha256
                )
                assertTrue(false, "Tampered EdDSA signature should be rejected")
            } catch let err as UpdateVerificationError {
                assertTrue(err == .signatureMismatch, "Invalid EdDSA signature rejected cleanly")
            } catch {
                assertTrue(false, "Unexpected bad-sig error: \(error)")
            }
        }

        // 6. Comprehensive activity coordinator blocks restart while ANY activity is active
        await MainActor.run {
            let coord = UpdateActivityCoordinator.shared
            for kind in UpdateActivityKind.allCases { coord.set(kind, active: false) }
            coord.set(.aiStreaming, active: true)
            coord.set(.terminalSession, active: true)
            assertTrue(coord.isBusy, "ActivityCoordinator reports busy when streaming + terminal active")
            assertTrue(coord.primaryReason?.contains("AI response streaming") == true, "Reports primary busy reason")
            assertTrue(!mgr.restartAndInstall(), "restartAndInstall refuses to terminate while busy")
            coord.set(.aiStreaming, active: false)
            coord.set(.terminalSession, active: false)
            assertTrue(!coord.isBusy, "ActivityCoordinator clears busy state when all tasks finish")
        }

        // 7. Real Homebrew Caskroom receipt + symlink ownership detection
        let fakeAppPath = (fakeCaskroom as NSString).appendingPathComponent("Installed/Mars.app")
        let fakeCaskDir = (fakeCaskroom as NSString).appendingPathComponent("Caskroom/mars")
        let detectedOwned = MarsInstallSource.detect(bundlePath: fakeAppPath, caskroomRoots: [fakeCaskDir])
        assertTrue(
            detectedOwned == .homebrewCask(installedVersion: "0.3.1", caskroomPath: fakeCaskDir),
            "Detects genuine Homebrew Cask ownership via .metadata + symlink target"
        )
        let unrelatedAppPath = (fakeCaskroom as NSString).appendingPathComponent("Unrelated/Mars.app")
        let detectedUnrelated = MarsInstallSource.detect(bundlePath: unrelatedAppPath, caskroomRoots: [fakeCaskDir])
        assertTrue(
            !detectedUnrelated.isHomebrew,
            "Does NOT misclassify unrelated Mars.app as Homebrew-managed even when Caskroom exists"
        )

        // 8. Fail-closed direct update when Sparkle engine is not configured
        await MainActor.run {
            mgr.startUpdate(rel)
            if case .failed(let msg, _) = mgr.state {
                assertTrue(msg.localizedCaseInsensitiveContains("EdDSA"), "Fails closed without Sparkle EdDSA engine: \(msg)")
            } else {
                assertTrue(false, "Expected fail-closed error, got \(mgr.state)")
            }
        }

        print("ALL_UPDATER_TESTS_PASSED")
    }
}
#endif
