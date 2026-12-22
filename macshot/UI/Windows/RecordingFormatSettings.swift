import AppKit

/// Settings › Recording › Output: the codec of new recordings
/// (`RecordingVideoFormat.codec`).
final class RecordingCodecPopup: NSPopUpButton {
    private static let codecs: [VideoCodec] = [.h264, .hevc]

    init() {
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: [L("H.264 (most compatible)"), L("HEVC (smaller files)")])
        selectItem(at: Self.codecs.firstIndex(of: RecordingVideoFormat.codec()) ?? 0)
        target = self
        action = #selector(codecChanged)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func codecChanged() {
        RecordingVideoFormat.store(Self.codecs[indexOfSelectedItem])
    }
}
