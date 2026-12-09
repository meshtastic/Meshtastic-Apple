//
//  IndoorAirQuality.swift
//  Meshtastic
//
//  Copyright(c) by Garth Vander Houwen on 4/10/24.
//

import Foundation
import SwiftUI

enum IaqDisplayMode: Int, CaseIterable, Identifiable {

	case pill = 0
	case dot = 1
	case text = 2
	case gauge = 3
	case gradient = 4
	/// The square tile node details and the Telemetry widget share.
	case tile = 5

	var id: Int { self.rawValue }
}

struct IndoorAirQuality: View {
	@State var isLegendOpen = false
	var iaq: Int = 0
	var displayMode: IaqDisplayMode = .pill
	let gradient = Iaq.gradient

	var body: some View {
		let iaqEnum = Iaq.getIaq(for: iaq)
		VStack {
			switch displayMode {
			case .pill:
				ZStack(alignment: .leading) {
					RoundedRectangle(cornerRadius: 10)
						.fill(iaqEnum.color)
						.frame(width: 125, height: 30)
					Label("IAQ \(iaq)", systemImage: iaq < 100 ? "aqi.low" : ((iaq > 100 && iaq < 201) ? "aqi.medium" : "aqi.high"))
						.padding(.leading, 4)
				}
			case .dot:
				VStack {
					HStack {
						Text("\(iaq)")
						Circle()
							.fill(iaqEnum.color)
							.frame(width: 10, height: 10)
					}
				}
			case .text:
				Text(iaqEnum.description)
					.font(.caption)
			case .gauge:
				Gauge(value: Double(iaq), in: 0...500) {
					Text("IAQ")
						.foregroundColor(iaqEnum.color)
				} currentValueLabel: {
					Text("\(Int(iaq))")
				}
				.tint(gradient)
				.gaugeStyle(.accessoryCircular)
			case .gradient:
				HStack {
					Gauge(value: Double(iaq), in: 0...500) {
						Text("IAQ")
							.foregroundColor(iaqEnum.color)
					} currentValueLabel: {
						Text("IAQ ")+Text("\(Int(iaq))")
							.foregroundColor(.gray)
					}
					.tint(gradient)
					.gaugeStyle(.accessoryLinear)
					Text(iaqEnum.description)
						.font(.caption)
				}
				.padding([.leading, .trailing])
			case .tile:
				IndexCompactWidget(systemImage: "aqi.low", title: "IAQ", value: iaq,
								   gradient: Iaq.gradient, category: iaqEnum.description, color: iaqEnum.color)
			}
		}
		.contentShape(Rectangle())
		.onTapGesture {
			isLegendOpen.toggle()
		}
		.accessibilityElement(children: .combine)
		.accessibilityLabel(String(localized: "Indoor Air Quality") + ", \(iaqEnum.description)")
		.accessibilityValue(isLegendOpen ? String(localized: "Legend shown") : String(localized: "Legend hidden"))
		.accessibilityAddTraits(.isButton)
		.accessibilityAction {
			isLegendOpen.toggle()
		}
		.hostedPopover(isPresented: self.$isLegendOpen, arrowEdge: .bottom, content: {
			VStack(spacing: 0.5) {
				IAQScale()
			}
			.presentationCompactAdaptation(.popover)
		})
	}
}

struct IndoorAirQuality_Previews: PreviewProvider {
	static var previews: some View {
		VStack {
			Text(".pill")
				.font(.title2)
			HStack {
				IndoorAirQuality(iaq: 6)
				IndoorAirQuality(iaq: 51)
			}
			HStack {
				IndoorAirQuality(iaq: 101)
				IndoorAirQuality(iaq: 201)
			}
			HStack {
				IndoorAirQuality(iaq: 350)
				IndoorAirQuality(iaq: 351)
			}
			Text(".dot")
				.font(.title2)
			HStack {
				IndoorAirQuality(iaq: 6, displayMode: .dot)
				IndoorAirQuality(iaq: 51, displayMode: .dot)
				IndoorAirQuality(iaq: 101, displayMode: .dot)
				IndoorAirQuality(iaq: 201, displayMode: .dot)
				IndoorAirQuality(iaq: 350, displayMode: .dot)
				IndoorAirQuality(iaq: 351, displayMode: .dot)
			}
			Text(".text")
				.font(.title2)
			HStack {
				IndoorAirQuality(iaq: 6, displayMode: .text)
				IndoorAirQuality(iaq: 51, displayMode: .text)
				IndoorAirQuality(iaq: 101, displayMode: .text)
			}
			HStack {
				IndoorAirQuality(iaq: 201, displayMode: .text)
				IndoorAirQuality(iaq: 350, displayMode: .text)
				IndoorAirQuality(iaq: 351, displayMode: .text)
			}
				Text(".gauge")
				.font(.title2)
			HStack(alignment: .top) {
				IndoorAirQuality(iaq: 6, displayMode: .gauge)
				IndoorAirQuality(iaq: 51, displayMode: .gauge)
				IndoorAirQuality(iaq: 101, displayMode: .gauge)
				IndoorAirQuality(iaq: 151, displayMode: .gauge)
			}
			HStack(alignment: .top) {
				IndoorAirQuality(iaq: 201, displayMode: .gauge)
				IndoorAirQuality(iaq: 251, displayMode: .gauge)
				IndoorAirQuality(iaq: 301, displayMode: .gauge)
				IndoorAirQuality(iaq: 351, displayMode: .gauge)
			}
			HStack(alignment: .top) {
				IndoorAirQuality(iaq: 401, displayMode: .gauge)
				IndoorAirQuality(iaq: 500, displayMode: .gauge)
			}
			Text(".gradient")
				.font(.title2)
			IndoorAirQuality(iaq: 6, displayMode: .gradient)
			IndoorAirQuality(iaq: 51, displayMode: .gradient)
			IndoorAirQuality(iaq: 101, displayMode: .gradient)
			IndoorAirQuality(iaq: 201, displayMode: .gradient)
			IndoorAirQuality(iaq: 351, displayMode: .gradient)
			IndoorAirQuality(iaq: 401, displayMode: .gradient)
			IndoorAirQuality(iaq: 500, displayMode: .gradient)

		}.previewLayout(.fixed(width: 300, height: 800))
	}
}
