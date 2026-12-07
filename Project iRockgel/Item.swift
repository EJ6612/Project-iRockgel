//
//  Item.swift
//  Project iRockgel
//
//  Created by Elijah Dodge on 12/7/26.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
