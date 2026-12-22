import Foundation

/// An item with a beginning and an end on the recording's clock.
protocol VideoTimedItem: Codable {
    var id: UUID { get set }
    var startTime: Double { get set }
    var endTime: Double { get set }
    /// Gives it another place, with everything in it that has a time.
    mutating func place(start: Double, end: Double)
}

extension VideoTimedItem {
    mutating func place(start: Double, end: Double) { (startTime, endTime) = (start, end) }
}

extension VideoZoomSegment: VideoTimedItem {}
extension VideoSpeedSegment: VideoTimedItem {}
extension VideoCutSegment: VideoTimedItem {}
extension VideoCameraLayoutSegment: VideoTimedItem {}
extension VideoCaptionSegment: VideoTimedItem {
    mutating func place(start: Double, end: Double) {
        move(to: start)
        trim(start: start, end: end)
    }
}
extension VideoTextSegment: VideoTimedItem {}
extension VideoCensorSegment: VideoTimedItem {}
extension VideoAnnotationSegment: VideoTimedItem {}

/// Duplicates an item of the timeline: right after the original, or in the
/// next gap where items may not overlap.
@MainActor
struct VideoItemCopies {
    let document: VideoEditorDocument
    private var project: VideoProject { document.project }

    /// Adds a copy as one undo step.
    /// - Returns: The copy, or nil when there is no room for one.
    func duplicate(_ selection: VideoSelection) -> VideoSelection? {
        switch selection {
        case .zoom(let id): return add(of: id, to: \.zooms, stacks: false, selection) { $0.takeOver(in: document.fillWindow) }
        case .speed(let id): return add(of: id, to: \.speeds, stacks: false, selection) { $0.automatic = nil }
        case .cut(let id): return add(of: id, to: \.cuts, stacks: false, selection) { $0.isAutomatic = false }
        case .cameraLayout(let id): return add(of: id, to: \.cameraLayouts, stacks: false, selection)
        case .caption(let id): return add(of: id, to: \.captions, stacks: false, selection)
        case .text(let id): return add(of: id, to: \.texts, stacks: true, selection)
        case .censor(let id): return add(of: id, to: \.censors, stacks: true, selection) { $0.leaveSearch() }
        case .annotation(let id): return add(of: id, to: \.annotations, stacks: true, selection)
        case .overlay(let id): return addOverlay(of: id, selection)
        case .audio(let id): return addSound(of: id, selection)
        case .insert(let id): return addInsert(of: id, selection)
        case .freeze(let id): return addFreeze(of: id, selection)
        case .marker(let id): return addMarker(of: id, selection)
        }
    }

    /// What is saved is all there is to an item, so a copy made that way
    /// misses nothing, settings of later versions included.
    private static func copy<Item: Codable>(_ item: Item) -> Item? {
        (try? JSONEncoder().encode(item)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
    }

    /// Where the edit ends for a copy. Behind the trim nobody would see it,
    /// unless the original is out there as well.
    private func limit(for end: Double) -> Double {
        end <= project.trimEnd + 0.0001 ? project.trimEnd : document.duration
    }

    private func add<Item: VideoTimedItem>(of id: UUID, to items: ReferenceWritableKeyPath<VideoProject, [Item]>, stacks: Bool,
                                           _ selection: VideoSelection, adjust: (inout Item) -> Void = { _ in }) -> VideoSelection? {
        guard let original = project[keyPath: items].first(where: { $0.id == id }), var item = Self.copy(original) else { return nil }
        let length = original.endTime - original.startTime, limit = limit(for: original.endTime)
        // A caption can be over within a freeze, where the recording stands still.
        guard length > 0 else { return nil }
        guard let place = stacks ? VideoItemPlacement.after(original.endTime, length: length, duration: limit)
                : VideoItemPlacement.nextGap(after: original.endTime, length: length,
                                             taken: project[keyPath: items].map { ($0.startTime, $0.endTime) }, duration: limit) else { return nil }
        item.id = UUID()
        item.place(start: place.0, end: place.1)
        adjust(&item)
        // A drawing may hold the video while it shows.
        var hold: VideoFreezeSegment?
        if let drawing = original as? VideoAnnotationSegment, let copy = item as? VideoAnnotationSegment,
           let freeze = project.freezes.first(where: { abs($0.atTime - drawing.holdTime) <= document.freezeFrameTolerance }) {
            hold = Self.copy(freeze)
            hold?.id = UUID()
            hold?.atTime = copy.holdTime
        }
        document.edit(VideoTimelineView.dragChange(for: selection)) { project in
            project[keyPath: items].append(item)
            if let hold { project.freezes.append(hold) }
        }
        return selection.with(item.id)
    }

    /// Overlays and sounds play in their own time, so where one ends on the
    /// recording's clock depends on what the edit does meanwhile.
    private func addOverlay(of id: UUID, _ selection: VideoSelection) -> VideoSelection? {
        guard let original = project.overlays.first(where: { $0.id == id }), let item = Self.copy(original) else { return nil }
        let mapping = VideoTimelineMapping(entries: document.sounds.clock.timeMap)
        let end = mapping.sourceTime(at: mapping.compositionTime(afterInsertsAt: original.startTime) + original.duration)
        item.id = UUID()
        item.startTime = VideoItemPlacement.after(end, length: min(original.duration, end - original.startTime), duration: limit(for: end)).0
        document.edit(VideoTimelineView.dragChange(for: selection)) { $0.overlays.append(item) }
        return selection.with(item.id)
    }

    private func addSound(of id: UUID, _ selection: VideoSelection) -> VideoSelection? {
        guard let original = project.audioClips.first(where: { $0.id == id }), let item = Self.copy(original) else { return nil }
        let end = document.sounds.clock.end(of: original)
        item.id = UUID()
        item.startTime = VideoItemPlacement.after(end, length: end - original.startTime, duration: limit(for: end)).0
        document.edit(VideoTimelineView.dragChange(for: selection)) { $0.audioClips.append(item) }
        return selection.with(item.id)
    }

    /// Inserts of one moment play one after the other, in their order.
    private func addInsert(of id: UUID, _ selection: VideoSelection) -> VideoSelection? {
        guard let index = project.inserts.firstIndex(where: { $0.id == id }), let item = Self.copy(project.inserts[index]) else { return nil }
        item.id = UUID()
        document.edit(VideoTimelineView.dragChange(for: selection)) { $0.inserts.insert(item, at: index + 1) }
        return selection.with(item.id)
    }

    /// Two freezes can't hold the same picture, so the copy stands where the
    /// original's block ends.
    private func addFreeze(of id: UUID, _ selection: VideoSelection) -> VideoSelection? {
        guard let original = project.freezes.first(where: { $0.id == id }), let item = Self.copy(original) else { return nil }
        let end = original.atTime + original.holdDuration
        guard let place = VideoItemPlacement.nextGap(after: end, length: original.holdDuration,
                                                     taken: project.freezes.map { ($0.atTime, $0.atTime + $0.holdDuration) },
                                                     duration: limit(for: original.atTime)) else { return nil }
        item.id = UUID()
        item.atTime = place.0
        document.edit(VideoTimelineView.dragChange(for: selection)) { $0.freezes.append(item) }
        return selection.with(item.id)
    }

    /// A marker takes no time: its copy stands a second later.
    private func addMarker(of id: UUID, _ selection: VideoSelection) -> VideoSelection? {
        guard var item = project.markers.first(where: { $0.id == id }) else { return nil }
        let limit = limit(for: item.time)
        item.id = UUID()
        repeat { item.time += 1 } while project.markers.contains { abs($0.time - item.time) < 0.01 }
        guard item.time <= limit else { return nil }
        document.edit(VideoTimelineView.dragChange(for: selection)) {
            $0.markers.append(item)
            $0.markers.sort { $0.time < $1.time }
        }
        return selection.with(item.id)
    }
}

extension VideoSelection {
    /// The same kind of item with another identity.
    func with(_ id: UUID) -> VideoSelection {
        switch self {
        case .zoom: return .zoom(id)
        case .censor: return .censor(id)
        case .text: return .text(id)
        case .cut: return .cut(id)
        case .speed: return .speed(id)
        case .freeze: return .freeze(id)
        case .caption: return .caption(id)
        case .annotation: return .annotation(id)
        case .overlay: return .overlay(id)
        case .insert: return .insert(id)
        case .audio: return .audio(id)
        case .cameraLayout: return .cameraLayout(id)
        case .marker: return .marker(id)
        }
    }
}
