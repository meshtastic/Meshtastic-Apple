//
//  Aqi.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/9/26.
//
//  The US EPA air quality index categories. Shared so the Telemetry widget can band the AQI too.
//

import SwiftUI

enum Aqi: Int, CaseIterable, Identifiable {
	case good = 0
	case moderate = 1
	case sensitive = 2
	case unhealthy = 3
	case veryUnhealthy = 4
	case hazardous = 5

	var id: Int { self.rawValue }

	/// The 0–500 scale as one gradient, for the AQI bar.
	static let gradient = Gradient(colors: [.green, .yellow, .orange, .red, .purple, Color(red: 0.50, green: 0.00, blue: 0.00)])
	var description: String {
		switch self {
		case .good:
			return String(localized: "Good", comment: "Aqi.description")
		case .moderate:
			return String(localized: "Moderate", comment: "Aqi.description")
		case .sensitive:
			return String(localized: "Unhealthy for Sensitive Groups", comment: "Aqi.description")
		case .unhealthy:
			return String(localized: "Unhealthy", comment: "Aqi.description")
		case .veryUnhealthy:
			return String(localized: "Very Unhealthy", comment: "Aqi.description")
		case .hazardous:
			return String(localized: "Hazardous", comment: "Aqi.description")
		}
	}
	var color: Color {
		switch self {
		case .good:
			return Color(uiColor: .systemGreen)
		case .moderate:
			return .yellow
		case .sensitive:
			return Color(uiColor: .systemOrange)
		case .unhealthy:
			return Color(uiColor: .systemRed)
		case .veryUnhealthy:
			return .purple
		case .hazardous:
			// Maroon, the EPA's color for Hazardous; the app calls it Color.magenta.
			return Color(red: 0.50, green: 0.00, blue: 0.00)
		}
	}
	var range: Range<Int> {
		switch self {
		case .good:
			return Range(0...50)
		case .moderate:
			return Range(51...100)
		case .sensitive:
			return Range(101...150)
		case .unhealthy:
			return Range(151...200)
		case .veryUnhealthy:
			return Range(201...300)
		case .hazardous:
			return Range(301...500)
		}
	}

	/// Clamps rather than traps: `value` comes from remote telemetry and is not range-checked.
	static func getAqi(for value: Int) -> Aqi {
		switch value {
		case ..<51: return .good
		case 51...100: return .moderate
		case 101...150: return .sensitive
		case 151...200: return .unhealthy
		case 201...300: return .veryUnhealthy
		default: return .hazardous
		}
	}

	/// SF Symbol for the AQI pill: aqi.low up to 100, aqi.medium for 101–200, aqi.high above.
	static func symbolName(for value: Int) -> String {
		switch value {
		case ...100:
			return "aqi.low"
		case 101...200:
			return "aqi.medium"
		default:
			return "aqi.high"
		}
	}
}
