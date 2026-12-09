// Playing a download with its server out of reach, end to end: a real AVPlayer plays a real (small,
// generated) segmented download (`clients/apple/TestMedia/offline-download`: 12 s of ffmpeg's
// `testsrc2` at 160x90 and a `sine` AAC track, fMP4 segments laid out as a download saves them)
// through the app's loopback HLS server, while the server the download came from is signed in and
// doesn't answer (`FakeRoute`, `RouteChangeHarness`). Nothing on the way to playing a download may
// wait for the server, and no connection error may show.
import Foundation
import Testing
@testable import Moonrise

@MainActor
@Suite(.serialized) struct OfflinePlaybackTests {
    /// The signed-in server (out of reach), a download of its title, and a player for it.
    @MainActor
    final class Run {
        let server: FakeMoonrise
        let route: FakeRoute
        let record: DownloadRecord
        let model: PlayerModel

        /// - segments: how many of the download's 6 segments are on the device (all: completed).
        /// - routeKnown: the app had found the server before it stopped answering (else it is
        ///   still looking, as at launch).
        init(segments: Int = 6, routeKnown: Bool) async throws {
            server = try FakeMoonrise()
            route = try FakeRoute(index: 0, server: server)
            let router = ConnectionRouter.shared
            router.debugTailnet = nil
            router.reset()
            if !routeKnown { route.set(.hung) }
            SourceStore.shared.signIn(Source(kind: .moonrise, name: "offline-test", address: route.url.absoluteString, username: "viewer"))
            let source = try #require(SourceStore.shared.server)
            if routeKnown {
                await router.refresh()
                #expect(router.isReachable)
                // Gone quiet with the device's network unchanged: the app still thinks it's there.
                route.set(.hung)
            }
            let item = try MoonriseClient.decodeItem(server.answer(method: "GET", path: "/v1/items/\(FakeMoonrise.itemId)", query: [:], headers: [:], body: Data(), route: 0).body)

            var rec = DownloadRecord(kind: .segments, state: segments == 6 ? .completed : .paused, title: item.displayTitle,
                                     sourceId: source.id, itemId: item.id, qualityLabel: "Original", fileExtension: "m3u8")
            rec.item = item
            rec.setBase = "/v1/items/\(item.id)/offline/copy"
            rec.segmentCount = 6
            rec.segmentsDone = segments
            rec.audioTracks = [1]
            rec.runtimeTicks = 120_000_000
            rec.progress = Double(segments) / 6
            record = rec
            try Self.placeFiles(of: rec, segments: segments)
            DownloadManager.shared.debugAdd(rec)
            model = PlayerModel(request: PlaybackRequest(target: .server(source, item)))
        }

        /// The download's files, as a download saves them: the master playlist, and each track's
        /// playlist, init segment and the first `segments` segments.
        private static func placeFiles(of rec: DownloadRecord, segments: Int) throws {
            let from = try #require(Bundle(for: FakeMoonrise.self).url(forResource: "offline-download", withExtension: nil))
            let to = DownloadManager.shared.segmented.hlsDirectory(rec.id)
            let fm = FileManager.default
            try? fm.removeItem(at: to)
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            try fm.copyItem(at: from.appendingPathComponent("master.m3u8"), to: to.appendingPathComponent("master.m3u8"))
            for track in ["video", "audio/1"] {
                let dir = to.appendingPathComponent(track, isDirectory: true)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                for name in ["index.m3u8", "init.mp4"] + (0..<segments).map({ "\($0).m4s" }) {
                    try fm.copyItem(at: from.appendingPathComponent(track).appendingPathComponent(name), to: dir.appendingPathComponent(name))
                }
            }
        }

        func finish() async {
            model.close()
            DownloadManager.shared.delete(record.id)
            // Nothing may hold the sign-out up.
            route.set(.up)
            await SourceStore.shared.signOut()
            route.stop()
        }

        /// Plays to `position` within `timeout` seconds, with no error shown on the way.
        func plays(past position: Double, within timeout: Double = 30) async throws {
            let began = TestWatch()
            while began.elapsed < timeout {
                #expect(model.errorMessage == nil, "error shown: \(model.errorMessage ?? "")")
                if model.errorMessage != nil { throw CancellationError() }
                if model.currentTime >= position, model.isPlaying { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            Issue.record("didn't play to \(position): at \(model.currentTime), playing \(model.isPlaying), buffering \(model.isBuffering)")
            throw CancellationError()
        }
    }

    /// Runs `body` on a new run, and always ends the run.
    private func withRun(segments: Int = 6, routeKnown: Bool, _ body: (Run) async throws -> Void) async throws {
        let run = try await Run(segments: segments, routeKnown: routeKnown)
        do {
            try await body(run)
        } catch {
            await run.finish()
            throw error
        }
        await run.finish()
    }

    /// The server stopped answering while the app was open (it still thinks the server is there):
    /// the download plays at once, from the device.
    @Test func aDownloadPlaysWithTheServerGoneQuiet() async throws {
        try await withRun(routeKnown: true) { run in
            let watch = TestWatch()
            await run.model.start()
            #expect(watch.elapsed < 1.5, "start waited \(watch.elapsed) s")
            #expect(run.model.local != nil)
            try await run.plays(past: 2)
        }
    }

    /// The app was suspended in the background since a download last played, and iOS took the
    /// loopback server's socket away meanwhile: the next download plays all the same (it showed
    /// "Could not connect to the server.").
    @Test func aDownloadPlaysAfterTheAppWasSuspended() async throws {
        try await withRun(routeKnown: false) { run in
            // A download played earlier: the loopback server is up.
            let earlier = try #require(await LocalHLSServer.shared.url(for: run.record.id, growing: false))
            let (_, answer) = try await URLSession.shared.data(from: earlier)
            #expect((answer as? HTTPURLResponse)?.statusCode == 200)
            LocalHLSServer.shared.debugReclaimSocket()
            await run.model.start()
            try await run.plays(past: 2)
        }
    }

    /// A download still downloading, played while the app is still looking for the server (at
    /// launch, the server gone): it plays what is on the device at once, without waiting for the
    /// look to end.
    @Test func aDownloadStillDownloadingStartsWithoutWaitingForTheServer() async throws {
        try await withRun(segments: 3, routeKnown: false) { run in
            let watch = TestWatch()
            await run.model.start()
            #expect(watch.elapsed < 1.5, "start waited \(watch.elapsed) s")
            try await run.plays(past: 1)
        }
    }
}
