//
//  DayView.swift
//  Project iRockgel
//

import Foundation
import SwiftUI

/// One day of the schedule (SRS 2.3.2): bars for all-day events and
/// checklists due with no time, then a scrolling 24-hour grid with the
/// events and timed checklist reminders as blocks. Overlapping blocks sit
/// side by side (SRS 2.3.2.6).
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

    static let hourHeight: CGFloat = 64
    static let labelWidth: CGFloat = 56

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

    /// SRS 2.3.2.5.2: events covering the whole day, and checklists due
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

    /// Hour labels and lines.
    private var hourGrid: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                HStack(alignment: .top, spacing: 4) {
                    Text(ScheduleFormatting.hourText(hour))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: Self.labelWidth - 8, alignment: .trailing)
                        .offset(y: -7)
                    VStack {
                        Divider()
                        Spacer()
                    }
                }
                .frame(height: Self.hourHeight, alignment: .top)
                .id(hour)
            }
        }
        .accessibilityHidden(true)
    }

    private var blocks: some View {
        GeometryReader { proxy in
            let columnsWidth = proxy.size.width - Self.labelWidth - 8
            ForEach(schedule.placements) { placement in
                let width = columnsWidth / CGFloat(placement.columnCount)
                let height = Self.points(
                    forMinutes: max(placement.endMinute - placement.startMinute, DayLayout.minimumBlockMinutes)
                )
                Group {
                    switch placement.item {
                    case let .event(event):
                        EventBlock(
                            event: event,
                            style: event.categoryStyle(other: otherCategory),
                            height: height,
                            onOpen: { onOpenEvent(event) },
                            onMove: { onMoveEvent(event, $0) },
                            onMovingChanged: onMovingChanged
                        )
                    case let .checklist(checklist):
                        ChecklistBlock(checklist: checklist) {
                            onOpenChecklist(checklist)
                        }
                    }
                }
                .frame(width: max(width - 2, 0), height: height - 2, alignment: .topLeading)
                .offset(
                    x: Self.labelWidth + CGFloat(placement.column) * width,
                    y: Self.points(forMinutes: placement.startMinute)
                )
            }
        }
        .frame(height: Self.hourHeight * 24)
    }

    static func points(forMinutes minutes: Int) -> CGFloat {
        CGFloat(minutes) / 60 * hourHeight
    }
}

/// An event in the grid, in its category's colour. Tap to open it; long
/// press and drag to move it in 15-minute steps (SRS 2.3.2.2).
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

    private static let snapMinutes = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(style.emoji) \(event.title)")
                .font(.caption.weight(.semibold))
                .lineLimit(height < 40 ? 1 : 2)
            if height >= 40 {
                Text(EventFormatting.timingText(start: event.start, end: event.end))
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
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
            "\(event.title), \(EventFormatting.timingText(start: event.start, end: event.end)), \(style.name)"
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onOpen)
        .accessibilityAction(named: "Move 15 minutes earlier") {
            onMove(-Self.snapMinutes)
        }
        .accessibilityAction(named: "Move 15 minutes later") {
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

    /// A drag distance in minutes, to the nearest 15.
    private static func snappedMinutes(for points: CGFloat) -> Int {
        let minutes = Double(points / DayView.hourHeight * 60)
        return Int((minutes / Double(snapMinutes)).rounded()) * snapMinutes
    }
}

/// A checklist due at a time, as a small marker in the grid.
private struct ChecklistBlock: View {
    let checklist: Checklist
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Label(checklist.title, systemImage: "checklist")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .foregroundStyle(.primary)
                .background(.fill.secondary, in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.tint, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Checklist due: \(checklist.title)")
    }
}
