//
//  DayView.swift
//  Project iRockgel
//

import Foundation
import SwiftUI

/// One day of the schedule (SRS R4): bars for events covering the whole
/// day and checklists due with no time, then a scrolling grid from 00:00 to
/// 23:59 with the events as blocks and the checklists due at a time as
/// markers. Overlapping blocks sit side by side (SRS R4.10).
struct DayView: View {
    let schedule: DaySchedule
    /// The saved "Other" category, for events with none.
    let otherCategory: EventCategory?
    let onOpenEvent: (Event) -> Void
    let onOpenChecklist: (Checklist) -> Void
    let onMoveEvent: (Event, Int) -> Void
    /// Called with true when an event is picked up to move, and false when
    /// it is let go, so the screen can ignore day swipes meanwhile.
    var onMovingChanged: (Bool) -> Void = { _ in }

    static let hourHeight: CGFloat = 80
    static let labelWidth: CGFloat = 64

    var body: some View {
        VStack(spacing: 0) {
            if !schedule.allDayEvents.isEmpty || !schedule.untimedChecklists.isEmpty {
                allDayBars
                Divider()
            }

            ScrollViewReader { scroller in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        hourGrid
                        blocks
                    }
                    .padding(.vertical, 8)
                    // Room for the + button over the last hours.
                    .padding(.bottom, 72)
                }
                .onAppear {
                    scroller.scrollTo(firstHour, anchor: .top)
                }
            }
        }
    }

    /// Where the grid starts scrolled to: 30 minutes before the first
    /// thing, or 8 AM on an empty day.
    private var firstHour: Int {
        guard let firstMinute = schedule.firstMinute else { return 8 }
        return max(0, firstMinute - 30) / 60
    }

    /// SRS R4.9 and R4.12: thin "sticky" bars, which stay put while the
    /// grid scrolls, for events covering the whole day and checklists due
    /// with no time.
    private var allDayBars: some View {
        let count = schedule.allDayEvents.count + schedule.untimedChecklists.count
        return ScrollView {
            allDayBarList
        }
        // Up to four bars show at once; more scroll.
        .frame(height: min(CGFloat(count), 4) * Self.allDayBarHeight + 16)
        .scrollBounceBehavior(.basedOnSize)
    }

    private static let allDayBarHeight: CGFloat = 30

    private var allDayBarList: some View {
        VStack(spacing: 4) {
            ForEach(schedule.allDayEvents) { event in
                let style = event.categoryStyle(other: otherCategory)
                Button {
                    onOpenEvent(event)
                } label: {
                    Text("\(style.emoji) \(event.title)")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .frame(height: Self.allDayBarHeight - 4)
                        .foregroundStyle(style.textColor)
                        .background(style.color, in: RoundedRectangle(cornerRadius: 6))
                }
                .accessibilityLabel("\(event.title), all day, \(style.name)")
            }

            ForEach(schedule.untimedChecklists) { checklist in
                Button {
                    onOpenChecklist(checklist)
                } label: {
                    Label(checklist.title, systemImage: "checklist")
                        .font(.subheadline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .frame(height: Self.allDayBarHeight - 4)
                        .foregroundStyle(.primary)
                        .background(.fill.secondary, in: RoundedRectangle(cornerRadius: 6))
                }
                .accessibilityLabel("Checklist due: \(checklist.title)")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// SRS R4.1: time markers down the left side, from 00:00 at the top
    /// to 23:59 at the bottom, with a line across at each one.
    private var hourGrid: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                timeMarker(ScheduleFormatting.hourText(hour))
                    .frame(height: Self.hourHeight, alignment: .top)
                    .id(hour)
            }
            timeMarker(ScheduleFormatting.timeText(minute: DayLayout.minutesPerDay - 1))
                .frame(height: 16, alignment: .top)
                .id(24)
        }
        .accessibilityHidden(true)
    }

    private func timeMarker(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text(text)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: Self.labelWidth - 8, alignment: .trailing)
                .offset(y: -7)
            VStack {
                Divider()
                Spacer(minLength: 0)
            }
        }
    }

    private var blocks: some View {
        GeometryReader { proxy in
            let columnsWidth = proxy.size.width - Self.labelWidth - 8
            // SRS R4.6 and R4.10: each event's top and bottom match its
            // times; overlapping ones share the width.
            ForEach(schedule.placements) { placement in
                let event = placement.item
                let width = columnsWidth / CGFloat(placement.columnCount)
                let height = Self.points(
                    forMinutes: max(placement.endMinute - placement.startMinute, DayLayout.minimumBlockMinutes)
                )
                EventBlock(
                    event: event,
                    style: event.categoryStyle(other: otherCategory),
                    height: height,
                    onOpen: { onOpenEvent(event) },
                    onMove: { onMoveEvent(event, $0) },
                    onMovingChanged: onMovingChanged
                )
                .frame(width: max(width - 2, 0), height: height - 2, alignment: .topLeading)
                .offset(
                    x: Self.labelWidth + CGFloat(placement.column) * width,
                    y: Self.points(forMinutes: placement.startMinute)
                )
            }

            // SRS R4.12: checklists due at a time, on top of the events.
            ForEach(markerRows) { row in
                ChecklistMarkerRow(
                    markers: row.markers,
                    maxLabelWidth: max(columnsWidth * 0.6, 80),
                    onOpen: onOpenChecklist
                )
                .frame(width: max(columnsWidth, 0), height: ChecklistMarkerRow.height)
                .offset(
                    x: Self.labelWidth,
                    y: Self.points(forMinutes: row.minute) - ChecklistMarkerRow.height / 2
                )
            }
        }
        .frame(height: Self.hourHeight * 24)
    }

    /// The checklist markers, one row for each time.
    private var markerRows: [MarkerRow] {
        var rows: [MarkerRow] = []
        for marker in schedule.checklistMarkers {
            if let last = rows.indices.last, rows[last].minute == marker.minute {
                rows[last].markers.append(marker)
            } else {
                rows.append(MarkerRow(minute: marker.minute, markers: [marker]))
            }
        }
        return rows
    }

    private struct MarkerRow: Identifiable {
        let minute: Int
        var markers: [ChecklistMarker]
        var id: Int { minute }
    }

    static func points(forMinutes minutes: Int) -> CGFloat {
        CGFloat(minutes) / 60 * hourHeight
    }
}

/// An event in the grid, filled with its category's colour, showing its
/// emoji, title and "start – end" (SRS R4.6). Tap to open it; long press
/// and drag to move it in 15-minute steps, keeping its length (SRS R4.7).
private struct EventBlock: View {
    let event: Event
    let style: CategoryStyle
    let height: CGFloat
    let onOpen: () -> Void
    let onMove: (Int) -> Void
    let onMovingChanged: (Bool) -> Void

    /// How far the event has been dragged, in minutes, while dragging.
    @GestureState private var dragMinutes = 0
    @GestureState private var isPressing = false

    private static let snapMinutes = DayLayout.dragStepMinutes

    /// Blocks shorter than this show everything on one line.
    private static let twoLineHeight: CGFloat = 36

    private var timing: String {
        EventFormatting.timingText(start: event.start, end: event.end)
    }

    var body: some View {
        Group {
            if height < Self.twoLineHeight {
                // A short event: emoji, title and times on one line.
                HStack(spacing: 4) {
                    Text("\(style.emoji) \(event.title)")
                        .font(.caption2.weight(.semibold))
                        .layoutPriority(1)
                    Text(timing)
                        .font(.caption2)
                }
                .lineLimit(1)
                .padding(.vertical, 1)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(style.emoji) \(event.title)")
                        .font(.caption.weight(.semibold))
                        .lineLimit(height < 56 ? 1 : 2)
                    Text(timing)
                        .font(.caption2)
                        .lineLimit(1)
                }
                .padding(.vertical, 3)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(style.textColor)
        .background(style.color, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.background, lineWidth: 1)
        }
        .scaleEffect(isPressing ? 1.03 : 1)
        .shadow(radius: isPressing ? 6 : 0)
        .animation(.snappy(duration: 0.15), value: isPressing)
        // Animated only while held: when let go, the block moves to its new
        // place in the same moment the offset goes back to zero, so
        // animating that would make it overshoot and slide back.
        .offset(y: DayView.points(forMinutes: dragMinutes))
        .animation(isPressing ? .snappy(duration: 0.15) : nil, value: dragMinutes)
        .zIndex(isPressing ? 1 : 0)
        .onChange(of: isPressing) { _, isPressing in
            onMovingChanged(isPressing)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .gesture(dragToMove)
        // VoiceOver reads it as one button, with move actions
        // (SRS 8.4.1).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(event.title), \(timing), \(style.name)"
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpen)
        .accessibilityAction(named: "Move \(Self.snapMinutes) minutes earlier") {
            onMove(-Self.snapMinutes)
        }
        .accessibilityAction(named: "Move \(Self.snapMinutes) minutes later") {
            onMove(Self.snapMinutes)
        }
    }

    private var dragToMove: some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isPressing) { value, state, _ in
                switch value {
                case .first(true), .second(true, _):
                    state = true
                default:
                    state = false
                }
            }
            .updating($dragMinutes) { value, state, _ in
                if case let .second(true, drag?) = value {
                    state = Self.snappedMinutes(for: drag.translation.height)
                }
            }
            .onEnded { value in
                if case let .second(true, drag?) = value {
                    onMove(Self.snappedMinutes(for: drag.translation.height))
                }
            }
    }

    /// A drag distance in minutes, to the nearest step.
    private static func snappedMinutes(for points: CGFloat) -> Int {
        DayLayout.steppedMinutes(Double(points / DayView.hourHeight * 60))
    }
}

/// The checklists due at one time (SRS R4.12): a line across the day at
/// that time, with a label for each checklist at the right. Only the labels
/// take taps, so the events under the line can still be tapped and dragged.
private struct ChecklistMarkerRow: View {
    static let height: CGFloat = 22

    let markers: [ChecklistMarker]
    let maxLabelWidth: CGFloat
    let onOpen: (Checklist) -> Void

    var body: some View {
        ZStack(alignment: .trailing) {
            Rectangle()
                .fill(.tint)
                .frame(height: 1.5)
                .allowsHitTesting(false)
            HStack(spacing: 4) {
                ForEach(markers) { marker in
                    Button {
                        onOpen(marker.checklist)
                    } label: {
                        Label(marker.checklist.title, systemImage: "checklist")
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(height: Self.height - 2)
                            .foregroundStyle(.primary)
                            .background(.background, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(.tint, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: maxLabelWidth / CGFloat(markers.count), alignment: .trailing)
                    .accessibilityLabel(
                        "Checklist due at \(ScheduleFormatting.timeText(minute: marker.minute)): \(marker.checklist.title)"
                    )
                }
            }
            .padding(.trailing, 4)
        }
    }
}
