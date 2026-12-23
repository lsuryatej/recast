import XCTest

final class SelectionPlannerTests: XCTestCase {
    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/\($0)") } }

    func testKindsAndUnsupported() {
        let s = SelectionPlanner.summarize(urls("a.MP4", "b.heic", "c.txt", "d.Opus"))
        XCTAssertEqual(s.kinds, [.video, .image, .audio])
        XCTAssertEqual(s.files.count, 3)
        XCTAssertEqual(s.unsupported.map(\.lastPathComponent), ["c.txt"])
    }

    func testMixedVideoAndAudioGetsAudioTargets() {
        let s = SelectionPlanner.summarize(urls("a.mov", "b.flac"))
        XCTAssertEqual(SelectionPlanner.commonTargets(for: s), [.mp3, .m4a, .wav])
    }

    func testMixedImageAndVideoHasNoCommonFormat() {
        let s = SelectionPlanner.summarize(urls("a.png", "b.mp4"))
        XCTAssertTrue(SelectionPlanner.commonTargets(for: s).isEmpty)
        XCTAssertTrue(SelectionPlanner.canShrink(s))
    }

    func testCombinePDFNeedsTwoImages() {
        XCTAssertFalse(SelectionPlanner.commonTargets(for: SelectionPlanner.summarize(urls("a.png"))).contains(.pdfCombined))
        XCTAssertTrue(SelectionPlanner.commonTargets(for: SelectionPlanner.summarize(urls("a.png", "b.jpg"))).contains(.pdfCombined))
    }

    func testDropsTargetEveryFileAlreadyHas() {
        let targets = SelectionPlanner.commonTargets(for: SelectionPlanner.summarize(urls("a.jpeg", "b.JPG")))
        XCTAssertFalse(targets.contains(.jpg))
        XCTAssertTrue(targets.contains(.png))
    }

    func testPDFsCannotShrink() {
        XCTAssertFalse(SelectionPlanner.canShrink(SelectionPlanner.summarize(urls("a.pdf"))))
    }

    func testRecentKeyIgnoresOrder() {
        XCTAssertEqual(SelectionPlanner.recentKey(for: SelectionPlanner.summarize(urls("a.mp4", "b.mp3"))),
                       SelectionPlanner.recentKey(for: SelectionPlanner.summarize(urls("b.mp3", "a.mp4"))))
    }
}

final class HandoffTests: XCTestCase {
    func testRoundTripKeepsAwkwardNames() throws {
        let files = ["/Users/x/Tom & Jerry.mp4", "/Users/x/a=b+c?#.wav", "/Users/x/naïve 100%.png"].map(URL.init(fileURLWithPath:))
        let url = try XCTUnwrap(Handoff.url(for: .convert(.format(.mp3), files)))
        guard case .convert(let choice, let parsed)? = Handoff.parse(url) else { return XCTFail("didn't parse \(url)") }
        XCTAssertEqual(choice, .format(.mp3))
        XCTAssertEqual(parsed.map(\.path), files.map(\.path))
    }

    func testDialogRoundTrip() throws {
        let url = try XCTUnwrap(Handoff.url(for: .dialog([URL(fileURLWithPath: "/tmp/Shoot.v2")])))
        guard case .dialog(let parsed, let shrink)? = Handoff.parse(url) else { return XCTFail() }
        XCTAssertEqual(parsed.map(\.path), ["/tmp/Shoot.v2"])
        XCTAssertFalse(shrink)
    }

    func testShrinkDialogRoundTrip() throws {
        let url = try XCTUnwrap(Handoff.url(for: .dialog([URL(fileURLWithPath: "/tmp/a.mp4")], shrink: true)))
        guard case .dialog(let parsed, let shrink)? = Handoff.parse(url) else { return XCTFail() }
        XCTAssertEqual(parsed.map(\.path), ["/tmp/a.mp4"])
        XCTAssertTrue(shrink)
    }

    func testRejectsUnknownHostsAndChoices() {
        XCTAssertNil(Handoff.parse(URL(string: "recast://delete?f=/tmp/a")!))
        XCTAssertNil(Handoff.parse(URL(string: "recast://convert?choice=fmt:exe&f=/tmp/a")!))
        XCTAssertNil(Handoff.parse(URL(string: "https://convert?choice=fmt:mp3")!))
    }

    func testChoiceTokens() {
        for choice in TargetFormat.allCases.map(ConvertChoice.format) + [0.05, 2.5, 8, 10, 1500].compactMap(ShrinkTarget.init(megabytes:)).map(ConvertChoice.shrink) {
            XCTAssertEqual(ConvertChoice(token: choice.token), choice)
        }
        XCTAssertEqual(ConvertChoice(token: "shrink:16"), .shrink(ShrinkTarget(megabytes: 16)!), "choices saved by 0.2.0 still load")
        for bad in ["shrink:0", "shrink:-5", "shrink:nan", "shrink:inf", "shrink:", "shrink:abc"] {
            XCTAssertNil(ConvertChoice(token: bad), bad)
        }
        XCTAssertNil(ConvertChoice(token: "garbage"))
    }
}

final class ShrinkTargetTests: XCTestCase {
    func testReadsTypedSizes() {
        XCTAssertEqual(ShrinkTarget(text: " 8 ")?.bytes, 8_000_000)
        XCTAssertEqual(ShrinkTarget(text: "2,5")?.bytes, 2_500_000)
        XCTAssertEqual(ShrinkTarget(text: "2.50")?.label, "2.5 MB")
        XCTAssertEqual(ShrinkTarget(text: "10.0")?.displayName, "Shrink Under 10 MB")
        for bad in ["", "big", "0", "-1", "0.01", "1e9", "1.2.3"] { XCTAssertNil(ShrinkTarget(text: bad), bad) }
    }
}

final class SupportTests: XCTestCase {
    func testMP3BitrateRoundsDown() {
        XCTAssertEqual(MP3Bitrate.floor(147), 128)   // LAME would have rounded 147 up to 160
        XCTAssertEqual(MP3Bitrate.floor(160), 160)
        XCTAssertEqual(MP3Bitrate.floor(5000), 320)
        XCTAssertNil(MP3Bitrate.floor(31))
    }

    func testPlainFolderDetection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("recast-tests-\(UUID().uuidString)")
        let dotted = root.appendingPathComponent("Shoot.v2", isDirectory: true)
        let package = root.appendingPathComponent("Thing.app", isDirectory: true)
        let file = root.appendingPathComponent("clip.mp4")
        try FileManager.default.createDirectory(at: dotted, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertTrue(FileKind.isPlainFolder(root))
        XCTAssertTrue(FileKind.isPlainFolder(dotted), "a folder with a dot in its name is still a folder")
        XCTAssertFalse(FileKind.isPlainFolder(package), ".app bundles are packages")
        XCTAssertFalse(FileKind.isPlainFolder(file))
    }

    func testUniqueOutputNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("recast-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(OutputNamer.uniqueURL(in: dir, base: "clip", ext: "mp3").lastPathComponent, "clip.mp3")
        try Data().write(to: dir.appendingPathComponent("clip.mp3"))
        try Data().write(to: dir.appendingPathComponent("clip (1).mp3"))
        XCTAssertEqual(OutputNamer.uniqueURL(in: dir, base: "clip", ext: "mp3").lastPathComponent, "clip (2).mp3")
        let temp = OutputNamer.tempURL(in: dir, base: "clip", ext: "mp3").lastPathComponent
        XCTAssertTrue(temp.hasPrefix(".clip.recast-") && temp.hasSuffix(".mp3"), temp)
    }

    func testChecksumFileParsing() {
        let hash = String(repeating: "ab", count: 32)
        XCTAssertEqual(Checksum.expectedSHA256(fromChecksumFile: Data("\(hash.uppercased())  ffmpeg.zip\n".utf8)), hash)
        XCTAssertNil(Checksum.expectedSHA256(fromChecksumFile: Data("<html>not found</html>".utf8)))
        XCTAssertNil(Checksum.expectedSHA256(fromChecksumFile: Data("abc123  ffmpeg.zip".utf8)))
    }

    func testSHA256OfFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("recast-sha-\(UUID().uuidString)")
        try Data("hello\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Checksum.sha256Hex(of: file), "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03")
    }

    func testSameFormatDetection() {
        XCTAssertTrue(TargetFormat.jpg.isSameFormat(as: URL(fileURLWithPath: "/a.JPEG")))
        XCTAssertTrue(TargetFormat.tiff.isSameFormat(as: URL(fileURLWithPath: "/a.tif")))
        XCTAssertFalse(TargetFormat.mp4.isSameFormat(as: URL(fileURLWithPath: "/a.mp4")), "re-encoding MP4 to H.264 is a real conversion")
    }
}
