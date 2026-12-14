//
//  DayLayout.swift
//  Project iRockgel
//

import Foundation

/// Works out where things go in the day view (SRS R4): which events cover
/// the whole day, and which column each other event sits in.
///
/// Positions are in minutes from midnight (0 to 1440), by the clock, so a
/// 3:00 PM event sits at 3:00 PM even on a day the clocks change. The screen
/// turns minutes into points. Kept apart from SwiftUI so it can be tested.
enum DayLayout {
    /// Minutes in a day. An event that runs past midnight ends at this value.
    static let minutesPerDay = 24 * 60

    /// Blocks are never drawn shorter than this, so short events stay
    /// readable. The same minimum is used when deciding what overlaps, so a
    /// short block never covers the one after it.
    ///
    /// 15 minutes, so a 15-minute event followed straight away by another
    /// (First dance, then Reception party, in the demo wedding) still has
    /// the full width, as SRS Table 4.5 expects.
    static let minimumBlockMinutes = 15

    /// Dragging an event moves it in steps of this many minutes (SRS R4.7).
    static let dragStepMinutes = 15

    /// A drag of `minutes` (any fraction), to the nearest whole step.
    static func steppedMinutes(_ minutes: Double) -> Int {
        Int((minutes / Double(dragStepMinutes)).rounded()) * dragStepMinutes
    }

    /// The start of an event added by tapping the day view at `minute`:
    /// the quarter hour at or before it, kept within the day.
    static func newEventStart(atMinute minute: Int) -> Int {
        let snapped = minute / newEventSnapMinutes * newEventSnapMinutes
        return min(max(snapped, 0), minutesPerDay - newEventSnapMinutes)
    }

    /// Events added by tapping the day view start on a multiple of this.
    static let newEventSnapMinutes = 15

    /// Where something falls on one day.
    enum DayPart: Equatable {
        /// It covers the whole day: shown as a thin bar above the time grid
        /// instead of a 24-hour block (SRS 2.3.2.5.2).
        case allDay
        /// It covers this part of the day, in minutes from midnight. An
        /// event that carries on into the next day ends at `minutesPerDay`
        /// and starts the next day at 0 (SRS 2.3.2.5.1).
        case minutes(start: Int, end: Int)
    }

    /// Where something from `start` to `end` falls on `day`, or nil if it
    /// isn't on that day at all.
    static func part(start: Date, end: Date, on day: Date, calendar: Calendar = .current) -> DayPart? {
        let dayStart = calendar.startOfDay(for: day)
        guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }

        // Not on this day for any of it. A zero-length event at the very
        // start of the day still counts.
        guard start < nextDayStart, end > dayStart || start == dayStart else { return nil }

        if start <= dayStart && end >= nextDayStart {
            return .allDay
        }

        let startMinute = start <= dayStart ? 0 : minuteOfDay(start, calendar: calendar)
        let endMinute = end >= nextDayStart ? minutesPerDay : minuteOfDay(end, calendar: calendar)
        return .minutes(start: startMinute, end: max(endMinute, startMinute))
    }

    /// Minutes from midnight by the clock, e.g. 900 for 3:00 PM.
    static func minuteOfDay(_ date: Date, calendar: Calendar = .current) -> Int {
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (time.hour ?? 0) * 60 + (time.minute ?? 0)
    }

    /// Something to place in the time grid, before columns are assigned.
    struct Segment<Item> {
        let item: Item
        let startMinute: Int
        let endMinute: Int
    }

    /// Where a segment goes: `column` out of `columnCount` side by side.
    /// Its width is 1 / `columnCount` of the day view (SRS 2.3.2.6).
    struct Placement<Item: Identifiable>: Identifiable {
        let item: Item
        let startMinute: Int
        let endMinute: Int
        let column: Int
        let columnCount: Int

        var id: Item.ID { item.id }
    }

    /// Splits overlapping segments into side-by-side columns (SRS 2.3.2.6).
    ///
    /// Segments are grouped into clusters: ones that overlap each other,
    /// directly or through a chain of overlaps. Within a cluster each goes in
    /// the leftmost column that is free at its start. Every segment in a
    /// cluster gets the same width, so the blocks line up neatly. The same
    /// method as the Android app.
    static func assignColumns<Item: Identifiable>(
        _ segments: [Segment<Item>],
        minimumMinutes: Int = minimumBlockMinutes
    ) -> [Placement<Item>] {
        // Earliest first; for equal starts, longer ones on the left.
        let sorted = segments.sorted { first, second in
            if first.startMinute != second.startMinute {
                return first.startMinute < second.startMinute
            }
            return first.endMinute > second.endMinute
        }

        // The bottom of a block as drawn (short ones are drawn taller).
        func visibleEnd(_ segment: Segment<Item>) -> Int {
            max(segment.endMinute, segment.startMinute + minimumMinutes)
        }

        var result: [Placement<Item>] = []
        // The cluster being built: each segment with its column, and the
        // bottom of the lowest block in each column so far.
        var cluster: [(segment: Segment<Item>, column: Int)] = []
        var columnBottoms: [Int] = []
        var clusterBottom = Int.min

        // Saves the finished cluster with its final column count.
        func closeCluster() {
            for (segment, column) in cluster {
                result.append(
                    Placement(
                        item: segment.item,
                        startMinute: segment.startMinute,
                        endMinute: segment.endMinute,
                        column: column,
                        columnCount: columnBottoms.count
                    )
                )
            }
            cluster.removeAll()
            columnBottoms.removeAll()
        }

        for segment in sorted {
            // Nothing in the current cluster reaches this one: start anew.
            if segment.startMinute >= clusterBottom {
                closeCluster()
            }

            // The leftmost column whose last block has ended by now.
            let column: Int
            if let freeColumn = columnBottoms.firstIndex(where: { $0 <= segment.startMinute }) {
                column = freeColumn
                columnBottoms[freeColumn] = visibleEnd(segment)
            } else {
                column = columnBottoms.count
                columnBottoms.append(visibleEnd(segment))
            }

            cluster.append((segment, column))
            clusterBottom = max(clusterBottom, visibleEnd(segment))
        }
        closeCluster()

        return result
    }
}

/// A checklist due at a time (SRS R4.12), drawn as a marker across the
/// time grid at that time. Markers don't take a column, so they never
/// narrow the events (SRS Table 4.5: Dinner keeps the full width with
/// "Hand to the DJ" at 18:00).
struct ChecklistMarker: Identifiable {
    let checklist: Checklist
    /// Minutes from midnight.
    let minute: Int

    var id: UUID { checklist.id }
}

/// Everything the day view shows for one day.
struct DaySchedule {
    /// Events covering the whole day, shown as bars above the time grid.
    var allDayEvents: [Event] = []
    /// Checklists due this day with no time, shown as bars above the grid.
    var untimedChecklists: [Checklist] = []
    /// The other events, placed in the time grid.
    var placements: [DayLayout.Placement<Event>] = []
    /// Checklists due this day at a time, earliest first.
    var checklistMarkers: [ChecklistMarker] = []

    /// The day's events, and the checklists due that day, laid out.
    init(day: Date, events: [Event], checklists: [Checklist], calendar: Calendar = .current) {
        var segments: [DayLayout.Segment<Event>] = []

        for event in events {
            switch DayLayout.part(start: event.start, end: event.end, on: day, calendar: calendar) {
            case .allDay:
                allDayEvents.append(event)
            case let .minutes(start, end):
                segments.append(.init(item: event, startMinute: start, endMinute: end))
            case nil:
                break
            }
        }

        for checklist in checklists {
            guard let dueDay = checklist.dueDay, calendar.isDate(dueDay, inSameDayAs: day) else { continue }
            if let minutes = checklist.dueTimeMinutes {
                checklistMarkers.append(ChecklistMarker(checklist: checklist, minute: minutes))
            } else {
                untimedChecklists.append(checklist)
            }
        }

        allDayEvents = allDayEvents.sortedByStart
        untimedChecklists = untimedChecklists.sortedByTitle
        checklistMarkers.sort { first, second in
            if first.minute != second.minute {
                return first.minute < second.minute
            }
            return first.checklist.title.localizedStandardCompare(second.checklist.title) == .orderedAscending
        }
        placements = DayLayout.assignColumns(segments)
    }

    /// The first minute anything starts in the time grid, if anything does.
    var firstMinute: Int? {
        (placements.map(\.startMinute) + checklistMarkers.map(\.minute)).min()
    }
}
