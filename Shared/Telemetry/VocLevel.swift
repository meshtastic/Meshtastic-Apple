//
//  VocLevel.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import SwiftUI

/// Sensirion VOC Index bands, the same thresholds the firmware's device screen uses.
/// 100 is the sensor's own learned baseline, so normal covers it.
enum VocLevel: Int, CaseIterable, Identifiable {
	case normal = 0
	case elevated = 1
	case high = 2

	var id: Int { self.rawValue }

	/// The 0–500 scale as one gradient for the VOC bar, changing color at the band edges
	/// (150 and 300).
	static let gradient = Gradient(stops: [
		.init(color: Color(uiColor: .systemGreen), location: 0),
		.init(color: Color(uiColor: .systemGreen), location: 0.27),
		.init(color: .yellow, location: 0.33),
		.init(color: .yellow, location: 0.57),
		.init(color: Color(uiColor: .systemRed), location: 0.63),
		.init(color: Color(uiColor: .systemRed), location: 1)
	])
	var description: String {
		switch self {
		case .normal:
			return String(localized: "Normal", comment: "VOC index of 150 or less")
		case .elevated:
			return String(localized: "Elevated", comment: "VOC index from 151 to 300")
		case .high:
			return String(localized: "High", comment: "VOC index above 300")
		}
	}
	var color: Color {
		switch self {
		case .normal:
			return Color(uiColor: .systemGreen)
		case .elevated:
			return .yellow
		case .high:
			return Color(uiColor: .systemRed)
		}
	}

	/// The index range the band covers, as numbers only.
	var range: String {
		switch self {
		case .normal: "0–150"
		case .elevated: "151–300"
		case .high: "301–500"
		}
	}

	/// The index as a whole number, rounded half away from zero. The band and the number shown
	/// both use it, so 150.5 reads 151 and Elevated rather than 150 and Elevated.
	static func roundedIndex(_ index: Float) -> Float {
		index.rounded(.toNearestOrAwayFromZero)
	}

	static func level(for index: Float) -> VocLevel {
		switch roundedIndex(index) {
		case ...150: .normal
		case ...300: .elevated
		default: .high
		}
	}
}
