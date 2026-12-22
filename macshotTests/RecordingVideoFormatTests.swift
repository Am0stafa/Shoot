import AVFoundation
import XCTest

/// How a take is recorded, as set in Settings.
@MainActor
final class RecordingVideoFormatTests: XCTestCase {

    // MARK: Codec

    func testTakesAreH264UnlessTheUserChoseHEVC() throws {
        let (defaults, name) = try ScratchDefaults.make(prefix: "video-format")
        defer { ScratchDefaults.discard(name) }
        XCTAssertEqual(RecordingVideoFormat.codec(in: defaults), .h264)
        for codec in [VideoCodec.hevc, .h264] {
            RecordingVideoFormat.store(codec, in: defaults)
            XCTAssertEqual(RecordingVideoFormat.codec(in: defaults), codec)
        }
        defaults.set("av1", forKey: RecordingVideoFormat.codecKey)
        XCTAssertEqual(RecordingVideoFormat.codec(in: defaults), .h264, "a choice of a later version")
    }

    func testTheSettingChoosesTheCodecAndMovesToAnotherMac() throws {
        try withDefaults([RecordingVideoFormat.codecKey: nil]) {
            let popup = RecordingCodecPopup()
            XCTAssertEqual(popup.indexOfSelectedItem, 0)
            popup.selectItem(at: 1)
            XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
            XCTAssertEqual(RecordingVideoFormat.codec(), .hevc)
            XCTAssertEqual(RecordingCodecPopup().indexOfSelectedItem, 1)

            let file = try SettingsPortability.exportData().data
            RecordingVideoFormat.store(.h264)
            try SettingsPortability.importData(file)
            XCTAssertEqual(RecordingVideoFormat.codec(), .hevc)
        }
    }

    private func today(_ width: Int = 3024, _ height: Int = 1964, fps: Int = 60) -> NSDictionary {
        VideoEncodingSettings.outputSettings(width: width, height: height, fps: fps, codec: .h264, quality: .high) as NSDictionary
    }

    func testH264TakesKeepTheirSettingsAndAskNoEncoder() {
        let encoding = RecordingVideoFormat.encoding(preferring: .h264, width: 3024, height: 1964, fps: 60) { _ in
            XCTFail("there is nothing to choose")
            return false
        }
        XCTAssertEqual(encoding.codec, .h264)
        XCTAssertEqual(encoding.settings as NSDictionary, today())
    }

    func testARefusedHEVCTakeIsRecordedAsBefore() throws {
        var asked: [[String: Any]] = []
        let encoding = RecordingVideoFormat.encoding(preferring: .hevc, width: 3024, height: 1964, fps: 60) {
            asked.append($0)
            return false
        }
        XCTAssertEqual(encoding.codec, .h264)
        XCTAssertEqual(encoding.settings as NSDictionary, today())
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?[AVVideoCodecKey] as? AVVideoCodecType, .hevc, "the encoder has to know what it is asked for")
    }

    func testHEVCTakesKeepAQualityInsteadOfABitrate() throws {
        let encoding = RecordingVideoFormat.encoding(preferring: .hevc, width: 3024, height: 1964, fps: 60) { _ in true }
        XCTAssertEqual(encoding.codec, .hevc)
        XCTAssertEqual(encoding.settings[AVVideoCodecKey] as? AVVideoCodecType, .hevc)
        // The same picture in the same colors.
        for key in [AVVideoWidthKey, AVVideoHeightKey, AVVideoColorPropertiesKey] {
            XCTAssertEqual(encoding.settings[key] as? NSObject, today()[key] as? NSObject, key)
        }
        let compression = try XCTUnwrap(encoding.settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        XCTAssertNotNil(compression[AVVideoQualityKey])
        XCTAssertNil(compression[AVVideoAverageBitRateKey], "a still screen would fill it")
        XCTAssertEqual(compression[AVVideoAllowFrameReorderingKey] as? Bool, false)
        XCTAssertLessThanOrEqual(try XCTUnwrap(compression[AVVideoMaxKeyFrameIntervalDurationKey] as? Double), 4)
        let still = RecordingVideoFormat.encoding(preferring: .hevc, width: 64, height: 64, fps: 0) { _ in true }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap((still.settings[AVVideoCompressionPropertiesKey] as? [String: Any])?[AVVideoMaxKeyFrameIntervalKey] as? Int), 1)
    }
}
