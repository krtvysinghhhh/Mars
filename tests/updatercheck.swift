#if MARS_UPDATER_TEST
import CryptoKit
import Foundation

@main
struct UpdaterCheckMain {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 4 else {
            fputs("Usage: updater-check <base-url> <public-key-b64> <v1-app-path>\n", stderr)
            exit(2)
        }
        let baseURL = args[1]
        let pubKey = args[2]
        let v1AppPath = args[3]

        func assertTrue(_ cond: Bool, _ msg: String) {
            if !cond {
                fputs("FAIL: \(msg)\n", stderr)
                exit(1)
            }
            print("PASS: \(msg)")
        }

        // 1. Version & OS eligibility checks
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
        assertTrue(
            !MarsSemVer.satisfiesMinimumOS("99.0"),
            "Minimum OS check rejects unsupported macOS 99.0"
        )
        assertTrue(
            MarsSemVer.satisfiesMinimumOS("13.0"),
            "Minimum OS check accepts macOS 13.0+"
        )

        // 2. HTTPS transport enforcement
        do {
            try UpdateSignatureVerifier.validateTransport(URL(string: "http://example.com/appcast.xml")!, allowLoopbackHTTP: false)
            assertTrue(false, "Should reject non-HTTPS remote URL")
        } catch let err as UpdateVerificationError {
            assertTrue(err == .insecureTransport, "Rejects non-HTTPS remote feed URL")
        } catch {
            assertTrue(false, "Unexpected transport error: \(error)")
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

        // 4. Newer release surfaces indicator, dismiss hides current only, newer still shows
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
            m.autoInstallEnabled = false
            return m
        }
        await mgr.checkForUpdates(userInitiated: true)
        let availableInfo = await MainActor.run { (mgr.availableRelease, mgr.shouldShowSidebarIndicator) }
        assertTrue(availableInfo.0?.shortVersion == "0.4.0", "Discovered newer release 0.4.0")
        assertTrue(availableInfo.1, "Sidebar indicator visible when newer release exists")

        await MainActor.run { mgr.dismissCurrentUpdate() }
        let hiddenAfterDismiss = await MainActor.run { !mgr.shouldShowSidebarIndicator }
        assertTrue(hiddenAfterDismiss, "Dismissing 0.4.0 hides indicator for 0.4.0")

        // 5. Download & verify valid EdDSA + SHA-256 signed release
        guard let validRelease = availableInfo.0 else { exit(1) }
        await MainActor.run {
            mgr.dismissedVersion = ""
            mgr.updateBusyState(active: true, reason: "AI response in progress")
        }
        await mgr.downloadAndVerify(release: validRelease, autoInstall: false, requireValidCodeSign: true)
        let stagedState = await MainActor.run { mgr.state }
        if case .readyToRestart(let rel, let reason) = stagedState {
            assertTrue(rel.shortVersion == "0.4.0", "Valid EdDSA + SHA-256 archive verified and staged")
            assertTrue(reason == "AI response in progress", "Deferred reason recorded while app is busy")
        } else {
            assertTrue(false, "Expected readyToRestart, got \(stagedState)")
        }

        // 6. Safe-to-quit gate refuses install while busy
        let blockedWhileBusy = await MainActor.run {
            !mgr.restartAndInstall(targetAppURL: URL(fileURLWithPath: v1AppPath), relaunch: false)
        }
        assertTrue(blockedWhileBusy, "Refuses to terminate/replace while active work is running")

        // 7. Install succeeds once idle (replaces disposable v1 bundle with v2 bundle)
        let installed = await MainActor.run {
            mgr.updateBusyState(active: false)
            return mgr.restartAndInstall(targetAppURL: URL(fileURLWithPath: v1AppPath), relaunch: false)
        }
        assertTrue(installed, "Deferred replacement launched cleanly once idle")

        // 8. Tampered / invalid EdDSA signature is rejected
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
            await badSigMgr.downloadAndVerify(release: badRel, autoInstall: false, requireValidCodeSign: true)
            let badState = await MainActor.run { badSigMgr.state }
            if case .failed(let msg, _) = badState {
                assertTrue(msg.localizedCaseInsensitiveContains("signature"), "Invalid EdDSA signature rejected: \(msg)")
            } else {
                assertTrue(false, "Expected signature failure, got \(badState)")
            }
        } else {
            assertTrue(false, "Expected release entry for bad-signature test")
        }

        // 9. Interrupted download (HTTP 503) fails cleanly and recovers on retry
        let flakyMgr = await MainActor.run {
            SoftwareUpdateManager(
                installSource: .directDownload,
                currentVersion: "0.3.1",
                currentBuild: 310,
                feedURL: URL(string: "\(baseURL)/appcast-flaky.xml")!,
                publicEDKey: pubKey,
                allowLoopbackHTTP: true
            )
        }
        await flakyMgr.checkForUpdates(userInitiated: true)
        if let flakyRel = await MainActor.run(body: { flakyMgr.availableRelease }) {
            await flakyMgr.downloadAndVerify(release: flakyRel, autoInstall: false, requireValidCodeSign: true)
            let firstAttempt = await MainActor.run { flakyMgr.state }
            if case .failed(let msg, _) = firstAttempt {
                assertTrue(msg.contains("503"), "First flaky attempt failed cleanly with HTTP 503")
            } else {
                assertTrue(false, "Expected HTTP 503 failure on first attempt, got \(firstAttempt)")
            }
            await flakyMgr.downloadAndVerify(release: flakyRel, autoInstall: false, requireValidCodeSign: true)
            let secondAttempt = await MainActor.run { flakyMgr.state }
            if case .readyToRestart = secondAttempt {
                assertTrue(true, "Retry after interrupted download succeeded and verified")
            } else {
                assertTrue(false, "Expected readyToRestart on retry, got \(secondAttempt)")
            }
        } else {
            assertTrue(false, "Expected release entry for flaky download test")
        }

        // 10. Homebrew Cask install source never overwrites via direct download
        let brewMgr = await MainActor.run {
            SoftwareUpdateManager(
                installSource: .homebrewCask,
                currentVersion: "0.3.1",
                currentBuild: 310,
                feedURL: URL(string: "\(baseURL)/appcast-valid.xml")!,
                publicEDKey: pubKey,
                allowLoopbackHTTP: true
            )
        }
        await brewMgr.checkForUpdates(userInitiated: true)
        let brewState = await MainActor.run { brewMgr.state }
        if case .available(let rel) = brewState {
            await brewMgr.downloadAndVerify(release: rel, autoInstall: false, requireValidCodeSign: true)
            let afterDirect = await MainActor.run { brewMgr.state }
            assertTrue(afterDirect == .available(rel), "Homebrew-managed install refuses direct-download overwrite")
        } else {
            assertTrue(false, "Expected Homebrew install to detect available update")
        }

        print("ALL_UPDATER_TESTS_PASSED")
    }
}
#endif
