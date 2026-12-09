//
//  Iaq.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 11/11/26.
//

import SwiftUI

enum Iaq: Int, CaseIterable, Identifiable {
	/// The 0–500 scale as one gradient, for the IAQ bar.
	static let gradient = Gradient(colors: [.green, .mint, .yellow, .orange, .red, .purple, .purple, .brown, .brown, .brown, .brown])

	case excellent = 0
	case good = 1
	case lightlyPolluted = 2
	case moderatelyPolluted = 3
	case heavilyPolluted = 4
	case severelyPolluted = 5
	case extremelyPolluted = 6

	var id: Int { self.rawValue }
	var description: String {
		switch self {
		case .excellent:
			return "Excellent"
		case .good:
			return "Good"
		case .lightlyPolluted:
			return "Lightly Polluted"
		case .moderatelyPolluted:
			return "Moderately Polluted"
		case .heavilyPolluted:
			return "Heavily Polluted"
		case .severelyPolluted:
			return "Severely Polluted"
		case .extremelyPolluted:
			return "Extremely Polluted"
		}
	}
	var color: Color {
		switch self {
		case .excellent:
			return Color(uiColor: .systemGreen)
		case .good:
			return .mint
		case .lightlyPolluted:
			return .yellow
		case .moderatelyPolluted:
			return Color(uiColor: .systemOrange)
		case .heavilyPolluted:
			return Color(uiColor: .systemRed)
		case .severelyPolluted:
			// Color.magenta in the app, which the widget extension doesn't build.
			return Color(red: 0.50, green: 0.00, blue: 0.00)
		case .extremelyPolluted:
			return .brown
		}
	}

	var range: Range<Int> {
		switch self {
		case .excellent:
			return Range(0...50)
		case .good:
			return Range(51...100)
		case .lightlyPolluted:
			return Range(101...150)
		case .moderatelyPolluted:
			return Range(151...200)
		case .heavilyPolluted:
			return Range(201...250)
		case .severelyPolluted:
			return Range(251...350)
		case .extremelyPolluted:
			return Range(351...500)
		}
	}
	/// Clamps rather than traps: `value` comes from remote telemetry and is not range-checked.
	static func getIaq(for value: Int) -> Iaq {
		switch value {
		case ..<51: return .excellent
		case 51...100: return .good
		case 101...150: return .lightlyPolluted
		case 151...200: return .moderatelyPolluted
		case 201...250: return .heavilyPolluted
		case 251...350: return .severelyPolluted
		default: return .extremelyPolluted
		}
	}
}
