import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import VulmetKit

final class ComponentUpdateCheckerTests: XCTestCase {
    func testVersionComparatorAcrossAllManagedRepoTagFormats() {
        // AccelVK
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v0.2.3", than: "v0.2.2"))
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "v0.2.3", than: "v0.2.3"))
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "0.2.3", than: "v0.2.3"))
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "v0.2.2", than: "v0.2.3"))

        // Patched bundled vkd3d-proton: upstream v3.2 must NOT falsely trigger over v3.2-vulmet.2,
        // while upstream v3.3 or a newer patch v3.2-vulmet.3 MUST trigger.
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "v3.2", than: "v3.2-vulmet.2"))
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "v3.2-vulmet.2", than: "v3.2-port86.2"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v3.3", than: "v3.2-vulmet.2"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v3.2-vulmet.3", than: "v3.2-vulmet.2"))

        // WineCX Rebased tags
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "runtime-v4.9.0", than: "runtime-v4.7.4"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "runtime-v5.0.0", than: "runtime-v5.0.0-beta1"))
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "runtime-v4.7.4", than: "runtime-v4.9.0"))

        // Gcenx Wine tags (Staging / Devel / RC)
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "wine-11.23-staging", than: "wine-11.18-staging"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v12.0-rc2", than: "v12.0-rc1"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v12.0", than: "v12.0-rc2"))

        // DXVK-macOS repack date tags, DXMT, and NVIDIA NVK
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v1.10.3-20230507-repack", than: "v1.10.3-20230101-repack"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v0.70", than: "v0.60"))
        XCTAssertTrue(ComponentVersionComparator.isNewer(candidate: "v3.4.1-nvk", than: "v3.4.0-nvk"))
        XCTAssertFalse(ComponentVersionComparator.isNewer(candidate: "3.4.1-nvk", than: "v3.4.1-nvk"))
    }

    func testExtractWineCXRebasedTagPrefersEngineIDAndDirectoryOverProbedWineVersion() {
        XCTAssertEqual(
            ComponentVersionComparator.extractWineCXRebasedTag(
                engineId: "winecx-rebased-runtime-v4.7.4",
                wineRoot: "/Users/test/Library/Application Support/Vulmet/Engines/winecx-rebased-runtime-v4.7.4/Wine",
                fallbackVersion: "wine-11.0"
            ),
            "runtime-v4.7.4"
        )
        XCTAssertEqual(
            ComponentVersionComparator.extractWineCXRebasedTag(
                engineId: nil,
                wineRoot: "/Users/test/Library/Application Support/Vulmet/Engines/winecx-rebased-runtime-v4.9.0/Wine",
                fallbackVersion: "wine-11.6"
            ),
            "runtime-v4.9.0"
        )
        XCTAssertEqual(
            ComponentVersionComparator.extractWineCXRebasedTag(
                engineId: nil,
                wineRoot: "/Users/test/CustomWine/Wine",
                fallbackVersion: "wine-11.6"
            ),
            "wine-11.6"
        )
    }

    func testInstalledOnlyEligibilityFiltersUninstalledAndFrozenComponents() {
        // Empty host -> nothing checked
        let emptyTargets = ComponentUpdatePolicy.eligibleTargets(for: ComponentInstallationSnapshot())
        XCTAssertTrue(emptyTargets.isEmpty)

        // AMD host with only AccelVK + DXVK-Upstream + frozen D3DMetal installed:
        // must ONLY include accelvk and dxvkUpstream (never nvidiaNVK, dxmt, dxvk, d3dmetal, or uninstalled Wine catalogs).
        let amdSnapshot = ComponentInstallationSnapshot(
            installedLayers: [
                .accelvk: "v0.2.2",
                .dxvkUpstream: "v2.5.3",
                .d3dmetal: "v1.0.0",
            ],
            hasNVIDIAGPU: false,
            nvidiaNVKProviderSource: nil,
            nvidiaNVKVersion: nil
        )
        let amdTargets = ComponentUpdatePolicy.eligibleTargets(for: amdSnapshot)
        XCTAssertEqual(amdTargets.map(\.componentID), [.accelvk, .dxvkUpstream])

        // NVIDIA GPU host without NVK installed: queries upstream tag metadata,
        // but evaluateUpdate returns nil so uninstalled NVK never nags the user.
        let nvidiaHostOnly = ComponentInstallationSnapshot(
            hasNVIDIAGPU: true,
            nvidiaNVKProviderSource: nil,
            nvidiaNVKVersion: nil
        )
        let nvidiaTargets = ComponentUpdatePolicy.eligibleTargets(for: nvidiaHostOnly)
        XCTAssertEqual(nvidiaTargets.map(\.componentID), [.nvidiaNVK])
        XCTAssertNil(nvidiaTargets[0].installedVersion)

        let nvkRelease = ComponentReleaseRecord(
            tagName: "v3.5.0-nvk",
            name: "v3.5.0-nvk",
            htmlURL: "https://github.com/HighDelay/nvidia-macos-driver-nvk/releases/tag/v3.5.0-nvk",
            assets: [
                ComponentReleaseAssetRecord(
                    name: "wine-nvk-provider-v3.5.0-nvk.tar.gz",
                    browserDownloadURL: "https://github.com/HighDelay/nvidia-macos-driver-nvk/releases/download/v3.5.0-nvk/wine-nvk-provider-v3.5.0-nvk.tar.gz",
                    size: 13_000_000
                )
            ]
        )
        XCTAssertNil(ComponentUpdatePolicy.evaluateUpdate(for: nvidiaTargets[0], releases: [nvkRelease]))

        // System-installed NVK provider -> notifies update with canOneClickInstall = false (opens GitHub)
        let systemNVKTarget = EligibleComponentTarget(
            componentID: .nvidiaNVK,
            installedVersion: "v3.4.0-nvk",
            nvidiaProviderSource: .system
        )
        let systemNVKUpdate = ComponentUpdatePolicy.evaluateUpdate(for: systemNVKTarget, releases: [nvkRelease])
        XCTAssertEqual(systemNVKUpdate?.latestVersion, "v3.5.0-nvk")
        XCTAssertEqual(systemNVKUpdate?.canOneClickInstall, false)

        // Vulmet-managed user-space NVK provider -> notifies update with canOneClickInstall = true
        let managedNVKTarget = EligibleComponentTarget(
            componentID: .nvidiaNVK,
            installedVersion: "v3.4.0-nvk",
            nvidiaProviderSource: .managed
        )
        let managedNVKUpdate = ComponentUpdatePolicy.evaluateUpdate(for: managedNVKTarget, releases: [nvkRelease])
        XCTAssertEqual(managedNVKUpdate?.latestVersion, "v3.5.0-nvk")
        XCTAssertEqual(managedNVKUpdate?.canOneClickInstall, true)
    }

    func testETag304MirrorFallbackAndTimeThrottleCache() throws {
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        let accelRelease = ComponentReleaseRecord(
            tagName: "v0.2.3",
            name: "AccelVK v0.2.3",
            htmlURL: "https://github.com/Tesget512/AccelVK/releases/tag/v0.2.3",
            assets: [
                ComponentReleaseAssetRecord(
                    name: "AccelVK-v0.2.3-macos-x86_64.tar.gz",
                    browserDownloadURL: "https://github.com/Tesget512/AccelVK/releases/download/v0.2.3/AccelVK-v0.2.3-macos-x86_64.tar.gz",
                    size: 6_553_193
                )
            ]
        )

        // Initial cold state must fetch with no If-None-Match header.
        XCTAssertTrue(ComponentUpdatePolicy.shouldFetchFromNetwork(entry: nil, now: t0, force: false))
        XCTAssertNil(ComponentUpdatePolicy.conditionalETag(for: nil))

        // 1. Direct GitHub response with ETag
        let directEntry = try XCTUnwrap(ComponentUpdatePolicy.applyFetchOutcome(
            previous: nil,
            componentID: .accelvk,
            outcome: .modified(releases: [accelRelease], etag: "W/\"etag-1\"", usedMirror: false),
            now: t0
        ))
        XCTAssertEqual(ComponentUpdatePolicy.conditionalETag(for: directEntry), "W/\"etag-1\"")
        XCTAssertFalse(ComponentUpdatePolicy.shouldFetchFromNetwork(
            entry: directEntry,
            now: t0.addingTimeInterval(3600),
            force: false
        ))
        XCTAssertTrue(ComponentUpdatePolicy.shouldFetchFromNetwork(
            entry: directEntry,
            now: t0.addingTimeInterval(3600),
            force: true
        ))
        XCTAssertTrue(ComponentUpdatePolicy.shouldFetchFromNetwork(
            entry: directEntry,
            now: t0.addingTimeInterval(ComponentUpdatePolicy.defaultThrottleInterval),
            force: false
        ))

        // 2. HTTP 304 Not Modified preserves cached releases and advances timestamp
        let t1 = t0.addingTimeInterval(ComponentUpdatePolicy.defaultThrottleInterval + 60)
        let after304 = try XCTUnwrap(ComponentUpdatePolicy.applyFetchOutcome(
            previous: directEntry,
            componentID: .accelvk,
            outcome: .notModified(etag: nil, usedMirror: false),
            now: t1
        ))
        XCTAssertEqual(after304.releases, [accelRelease])
        XCTAssertEqual(after304.etag, "W/\"etag-1\"")
        XCTAssertEqual(after304.lastCheckedAt, t1.timeIntervalSince1970)

        // 3. Mirror response without ETag smoothly falls back to 12-hour time-throttle caching
        let t2 = t1.addingTimeInterval(ComponentUpdatePolicy.defaultThrottleInterval + 60)
        let mirrorEntry = try XCTUnwrap(ComponentUpdatePolicy.applyFetchOutcome(
            previous: after304,
            componentID: .accelvk,
            outcome: .modified(releases: [accelRelease], etag: nil, usedMirror: true),
            now: t2
        ))
        XCTAssertNil(mirrorEntry.etag)
        XCTAssertTrue(mirrorEntry.usedMirror)
        XCTAssertNil(ComponentUpdatePolicy.conditionalETag(for: mirrorEntry))
        XCTAssertFalse(ComponentUpdatePolicy.shouldFetchFromNetwork(
            entry: mirrorEntry,
            now: t2.addingTimeInterval(6 * 3600),
            force: false
        ))
        XCTAssertTrue(ComponentUpdatePolicy.shouldFetchFromNetwork(
            entry: mirrorEntry,
            now: t2.addingTimeInterval(12 * 3600 + 1),
            force: false
        ))

        // 4. Offline / error silently preserves previous cached entry
        let afterFailure = ComponentUpdatePolicy.applyFetchOutcome(
            previous: mirrorEntry,
            componentID: .accelvk,
            outcome: .failed,
            now: t2.addingTimeInterval(13 * 3600)
        )
        XCTAssertEqual(afterFailure, mirrorEntry)

        // 5. Disk cache round-trip
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vulmet-comp-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cacheURL = tmpDir.appendingPathComponent(ComponentUpdateCacheStore.fileName)
        var doc = ComponentUpdateCacheDocument()
        doc.setEntry(mirrorEntry)
        ComponentUpdateCacheStore.save(doc, to: cacheURL)
        let reloaded = ComponentUpdateCacheStore.load(from: cacheURL)
        XCTAssertEqual(reloaded, doc)
    }

    func testSkipVersionHidesSkippedTagAndReNotifiesOnNewerRelease() throws {
        let suiteName = "org.vulmet.tests.component-updates.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Auto-check defaults to true when unset
        XCTAssertTrue(ComponentUpdatePolicy.isAutoCheckEnabled(in: defaults))
        defaults.set(false, forKey: VulmetDefaults.Keys.autoCheckComponentUpdates)
        XCTAssertFalse(ComponentUpdatePolicy.isAutoCheckEnabled(in: defaults))

        let target = EligibleComponentTarget(componentID: .accelvk, installedVersion: "v0.2.2")
        let v023 = ComponentReleaseRecord(
            tagName: "v0.2.3",
            name: "AccelVK v0.2.3",
            htmlURL: "https://github.com/Tesget512/AccelVK/releases/tag/v0.2.3",
            assets: [
                ComponentReleaseAssetRecord(
                    name: "AccelVK-v0.2.3-macos-x86_64.tar.gz",
                    browserDownloadURL: "https://github.com/Tesget512/AccelVK/releases/download/v0.2.3/AccelVK-v0.2.3-macos-x86_64.tar.gz",
                    size: 6_553_193
                )
            ]
        )
        let v024 = ComponentReleaseRecord(
            tagName: "v0.2.4",
            name: "AccelVK v0.2.4",
            htmlURL: "https://github.com/Tesget512/AccelVK/releases/tag/v0.2.4",
            assets: [
                ComponentReleaseAssetRecord(
                    name: "AccelVK-v0.2.4-macos-x86_64.tar.gz",
                    browserDownloadURL: "https://github.com/Tesget512/AccelVK/releases/download/v0.2.4/AccelVK-v0.2.4-macos-x86_64.tar.gz",
                    size: 6_600_000
                )
            ]
        )

        // Visible before skipping
        let initial = ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [v023],
            skippedVersions: ComponentUpdatePolicy.skippedVersions(in: defaults)
        )
        XCTAssertEqual(initial?.latestVersion, "v0.2.3")
        XCTAssertEqual(initial?.canOneClickInstall, true)

        // Skip v0.2.3 -> hidden
        ComponentUpdatePolicy.skipVersion("v0.2.3", for: .accelvk, in: defaults)
        let skippedMap = ComponentUpdatePolicy.skippedVersions(in: defaults)
        XCTAssertNil(ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [v023],
            skippedVersions: skippedMap
        ))

        // When v0.2.4 releases -> automatically notifies again
        let nextRelease = ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [v024, v023],
            skippedVersions: skippedMap
        )
        XCTAssertEqual(nextRelease?.latestVersion, "v0.2.4")

        // Clearing skipped restores v0.2.3
        ComponentUpdatePolicy.clearAllSkippedVersions(in: defaults)
        let restored = ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [v023],
            skippedVersions: ComponentUpdatePolicy.skippedVersions(in: defaults)
        )
        XCTAssertEqual(restored?.latestVersion, "v0.2.3")

        // Banner signature stability & sensitivity
        let sigA = ComponentUpdatePolicy.bannerSignature(for: [try XCTUnwrap(initial)])
        let sigB = ComponentUpdatePolicy.bannerSignature(for: [try XCTUnwrap(nextRelease)])
        XCTAssertEqual(sigA, "accelvk=v0.2.3")
        XCTAssertNotEqual(sigA, sigB)
    }

    func testParserAndGcenxChannelFilteringAndCDNCandidateCompatibility() throws {
        // Verify every ManagedComponentID API URL is eligible for DownloadSourceResolver CDN mirror fallback
        for component in ManagedComponentID.allCases {
            let candidates = DownloadSourceResolver.metadataCandidateURLs(
                for: component.releasesAPIURL,
                preferOfficialFirst: true
            )
            XCTAssertGreaterThan(candidates.count, 1, "\(component.rawValue) must include CDN mirror fallbacks")
            XCTAssertFalse(candidates[0].isMirror, "Official API should be tried first for ETag/304 quota savings")
            XCTAssertTrue(candidates.dropFirst().allSatisfy(\.isMirror))
        }

        // Parse AccelVK releases JSON, skipping drafts and keeping archive + sha256 sidecar
        let accelJSON = """
        [
          {
            "tag_name": "v9.9.9",
            "draft": true,
            "prerelease": false,
            "assets": [
              { "name": "AccelVK-v9.9.9-macos-x86_64.tar.gz", "browser_download_url": "https://example.com/draft.tar.gz", "size": 100 }
            ]
          },
          {
            "tag_name": "v0.2.3",
            "name": "AccelVK v0.2.3",
            "html_url": "https://github.com/Tesget512/AccelVK/releases/tag/v0.2.3",
            "published_at": "2026-12-17T08:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              { "name": "AccelVK-v0.2.3-macos-x86_64.tar.gz", "browser_download_url": "https://github.com/Tesget512/AccelVK/releases/download/v0.2.3/AccelVK-v0.2.3-macos-x86_64.tar.gz", "size": 6553193 },
              { "name": "AccelVK-v0.2.3-macos-x86_64.tar.gz.sha256", "browser_download_url": "https://github.com/Tesget512/AccelVK/releases/download/v0.2.3/AccelVK-v0.2.3-macos-x86_64.tar.gz.sha256", "size": 101 },
              { "name": "README.txt", "browser_download_url": "https://example.com/readme.txt", "size": 50 }
            ]
          }
        ]
        """
        let parsedAccel = try ComponentReleaseParser.parseReleasesJSON(Data(accelJSON.utf8), for: .accelvk)
        XCTAssertEqual(parsedAccel.count, 1)
        XCTAssertEqual(parsedAccel[0].tagName, "v0.2.3")
        XCTAssertEqual(parsedAccel[0].assets.map(\.name), [
            "AccelVK-v0.2.3-macos-x86_64.tar.gz",
            "AccelVK-v0.2.3-macos-x86_64.tar.gz.sha256",
        ])

        // Gcenx Staging user should compare against Staging releases rather than Devel/12.0 RC
        let gcenxReleases: [ComponentReleaseRecord] = [
            ComponentReleaseRecord(
                tagName: "v12.0-rc1",
                name: "Wine 12.0 RC1",
                htmlURL: "https://github.com/Gcenx/macOS_Wine_builds/releases/tag/v12.0-rc1",
                prerelease: true,
                assets: [
                    ComponentReleaseAssetRecord(name: "wine-12.0-rc1-osx64.tar.xz", browserDownloadURL: "https://example.com/12rc1.tar.xz", size: 100)
                ]
            ),
            ComponentReleaseRecord(
                tagName: "wine-11.23-devel",
                name: "Wine Devel 11.23",
                htmlURL: "https://github.com/Gcenx/macOS_Wine_builds/releases/tag/wine-11.23-devel",
                prerelease: false,
                assets: [
                    ComponentReleaseAssetRecord(name: "wine-devel-11.23-osx64.tar.xz", browserDownloadURL: "https://example.com/11.23-devel.tar.xz", size: 100)
                ]
            ),
            ComponentReleaseRecord(
                tagName: "wine-11.20-staging",
                name: "Wine Staging 11.20",
                htmlURL: "https://github.com/Gcenx/macOS_Wine_builds/releases/tag/wine-11.20-staging",
                prerelease: false,
                assets: [
                    ComponentReleaseAssetRecord(name: "wine-staging-11.20-osx64.tar.xz", browserDownloadURL: "https://example.com/11.20-staging.tar.xz", size: 100)
                ]
            ),
        ]
        let stagingTarget = EligibleComponentTarget(
            componentID: .wineGcenx,
            installedVersion: "wine-11.18-staging",
            gcenxChannel: .staging
        )
        let stagingUpdate = ComponentUpdatePolicy.evaluateUpdate(for: stagingTarget, releases: gcenxReleases)
        XCTAssertEqual(stagingUpdate?.latestVersion, "wine-11.20-staging")
    }

    func testAccelVKv023ToV024UpdateContractAndNoBlockingBannerOverlay() throws {
        let suiteName = "org.vulmet.tests.banner-contract.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let release = ComponentReleaseRecord(
            tagName: "v0.2.4",
            name: "AccelVK v0.2.4",
            htmlURL: "https://github.com/Tesget512/AccelVK/releases/tag/v0.2.4",
            publishedAt: "2026-12-18T06:00:00Z",
            prerelease: false,
            assets: [
                ComponentReleaseAssetRecord(
                    name: "AccelVK-v0.2.4-macos-x86_64.tar.gz",
                    browserDownloadURL: "https://github.com/Tesget512/AccelVK/releases/download/v0.2.4/AccelVK-v0.2.4-macos-x86_64.tar.gz",
                    size: 6_558_195
                ),
                ComponentReleaseAssetRecord(
                    name: "AccelVK-v0.2.4-macos-x86_64.tar.gz.sha256",
                    browserDownloadURL: "https://github.com/Tesget512/AccelVK/releases/download/v0.2.4/AccelVK-v0.2.4-macos-x86_64.tar.gz.sha256",
                    size: 101
                ),
            ]
        )
        let target = EligibleComponentTarget(componentID: .accelvk, installedVersion: "v0.2.3")
        let update = try XCTUnwrap(ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [release],
            skippedVersions: ComponentUpdatePolicy.skippedVersions(in: defaults)
        ))
        XCTAssertEqual(update.currentVersion, "v0.2.3")
        XCTAssertEqual(update.latestVersion, "v0.2.4")
        XCTAssertTrue(update.canOneClickInstall)
        XCTAssertEqual(update.settingsSection, .layers)
        XCTAssertEqual(ComponentUpdatePolicy.bannerSignature(for: [update]), "accelvk=v0.2.4")

        // Skip version suppresses banner and clearing restores it.
        ComponentUpdatePolicy.skipVersion(update.latestVersion, for: update.componentID, in: defaults)
        XCTAssertNil(ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [release],
            skippedVersions: ComponentUpdatePolicy.skippedVersions(in: defaults)
        ))
        ComponentUpdatePolicy.clearAllSkippedVersions(in: defaults)
        XCTAssertNotNil(ComponentUpdatePolicy.evaluateUpdate(
            for: target,
            releases: [release],
            skippedVersions: ComponentUpdatePolicy.skippedVersions(in: defaults)
        ))

        // Source guard: top banners in VulmetApp.swift must never place a hit-testing Color in `.overlay(...)`.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let vulmetAppURL = repoRoot.appendingPathComponent("Sources/Vulmet/VulmetApp.swift")
        let source = try String(contentsOf: vulmetAppURL, encoding: .utf8)
        XCTAssertFalse(
            source.contains(".overlay(Color.accentColor"),
            "ComponentUpdateBannerView must tint via .background(..., ignoresSafeAreaEdges: []) instead of a hit-blocking .overlay(Color...)."
        )
        XCTAssertFalse(
            source.contains(".overlay(Color.orange"),
            "Top error banner must tint via .background(..., ignoresSafeAreaEdges: []) instead of a hit-blocking .overlay(Color...)."
        )
    }

    @MainActor
    func testTopBannerBackgroundTintAllowsAllFourControlsToReceiveClicks() {
        final class ActionRecorder {
            var fired: [String] = []
        }

        struct ProbeBanner: View {
            let recorder: ActionRecorder
            var body: some View {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.circle.fill")
                    Text("组件可更新：AccelVK (RADV) v0.2.3 → v0.2.4")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)
                    Spacer(minLength: 8)
                    Button {
                        recorder.fired.append("update")
                    } label: {
                        Label("一键更新", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .fixedSize(horizontal: true, vertical: false)
                    Button {
                        recorder.fired.append("view")
                    } label: {
                        Text("查看")
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .fixedSize(horizontal: true, vertical: false)
                    Button {
                        recorder.fired.append("skip")
                    } label: {
                        Text("跳过此版本")
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .fixedSize(horizontal: true, vertical: false)
                    Button {
                        recorder.fired.append("dismiss")
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08), ignoresSafeAreaEdges: [])
                .background(.bar, ignoresSafeAreaEdges: [])
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        for width in [CGFloat(960), CGFloat(620)] {
            let recorder = ActionRecorder()
            let win = NSWindow(
                contentRect: NSRect(x: 100, y: 100, width: width, height: 180),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.isReleasedWhenClosed = false
            let host = NSHostingView(
                rootView: VStack(spacing: 0) {
                    ProbeBanner(recorder: recorder)
                    Divider()
                    Spacer()
                }
                .frame(width: width, height: 180)
            )
            win.contentView = host
            win.makeKeyAndOrderFront(nil)
            win.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))

            let sortedControlViews = host.subviews.sorted { $0.frame.minX < $1.frame.minX }
            XCTAssertGreaterThanOrEqual(sortedControlViews.count, 4, "All 4 banner controls must lay out at width \(width)")

            for (idx, sub) in sortedControlViews.enumerated() {
                XCTAssertLessThanOrEqual(sub.frame.maxX, width, "Control \(idx) must stay within banner width \(width)")
                let ptInWin = host.convert(NSPoint(x: sub.frame.midX, y: sub.frame.midY), to: nil)
                let target = host.hitTest(ptInWin)
                XCTAssertNotNil(target)
                let t0 = ProcessInfo.processInfo.systemUptime
                guard let down = NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: ptInWin,
                    modifierFlags: [],
                    timestamp: t0,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: 200 + idx * 2,
                    clickCount: 1,
                    pressure: 1
                ),
                let up = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: ptInWin,
                    modifierFlags: [],
                    timestamp: t0 + 0.02,
                    windowNumber: win.windowNumber,
                    context: nil,
                    eventNumber: 201 + idx * 2,
                    clickCount: 1,
                    pressure: 0
                ) else {
                    XCTFail("Failed to construct synthetic NSEvent")
                    continue
                }
                if target is NSControl {
                    NSApp.postEvent(up, atStart: true)
                    win.sendEvent(down)
                } else {
                    win.sendEvent(down)
                    win.sendEvent(up)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }

            let firedSet = Set(recorder.fired)
            XCTAssertEqual(
                firedSet,
                Set(["update", "view", "skip", "dismiss"]),
                "All 4 banner actions must fire on real clicks at width \(width), got \(recorder.fired)"
            )
            win.close()
        }
    }
}
