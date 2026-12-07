//
//  String+Trimmed.swift
//  Project iRockgel
//

import Foundation

extension String {
    /// The text without spaces or line breaks at either end.
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
