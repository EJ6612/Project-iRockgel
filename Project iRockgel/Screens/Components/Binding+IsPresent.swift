//
//  Binding+IsPresent.swift
//  Project iRockgel
//

import SwiftUI

extension Binding where Value == Bool {
    /// True while `value` holds something. Setting it to false clears
    /// `value`. For alerts and dialogs about an optional item, such as the
    /// checklist waiting to be deleted.
    init<Wrapped>(isPresent value: Binding<Wrapped?>) {
        self.init(
            get: { value.wrappedValue != nil },
            set: { isPresented in
                if !isPresented {
                    value.wrappedValue = nil
                }
            }
        )
    }
}
