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

/// Settings › Recording › Output: whether a Retina display is recorded at half
/// its width and height (`RecordingVideoFormat.pixelsPerPoint`).
final class RecordRetinaAt1xCheckbox: NSButton {
    init() {
        super.init(frame: .zero)
        setButtonType(.switch)
        title = L("Record Retina displays at 1x")
        state = RecordingVideoFormat.recordsAt1x() ? .on : .off
        target = self
        action = #selector(changed)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func changed() {
        UserDefaults.standard.set(state == .on, forKey: RecordingVideoFormat.recordsAt1xKey)
    }
}
