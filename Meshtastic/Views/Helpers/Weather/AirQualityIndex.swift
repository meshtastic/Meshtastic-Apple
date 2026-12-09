//
//  AQICircleDisplay.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 2/4/23.
//
import SwiftUI

enum AqiDisplayMode: Int, CaseIterable, Identifiable {

	case pill = 0
	case dot = 1
	case text = 2
	case gauge = 3
	case gradient = 4
	/// The square tile node details and the Telemetry widget share.
	case tile = 5

	var id: Int { self.rawValue }
}

struct AirQualityIndex: View {
	@State var isLegendOpen = false
	var aqi: Int
	var displayMode: AqiDisplayMode = .pill
	let gradient = Aqi.gradient

	var body: some View {

		let aqiEnum = Aqi.getAqi(for: aqi)
		VStack {
			switch displayMode {
			case .pill:
				ZStack(alignment: .leading) {
					RoundedRectangle(cornerRadius: 10)
						.fill(aqiEnum.color)
						.frame(width: 125, height: 30)
					Label("AQI \(aqi)", systemImage: Aqi.symbolName(for: aqi))
						.padding(.leading, 4)
				}
			case .dot:
				VStack {
					HStack {
						Text("\(aqi)")
						Circle()
							.fill(aqiEnum.color)
							.frame(width: 10, height: 10)
					}
				}
			case .text:
				Text(aqiEnum.description)
					.font(.caption)
			case .gauge:
				Gauge(value: Double(aqi), in: 0...500) {

							Text("AQI")
								.foregroundColor(aqiEnum.color)
						} currentValueLabel: {
							Text("\(Int(aqi))")
						}
						.tint(gradient)
						.gaugeStyle(.accessoryCircular)
			case .gradient:
				HStack {
					Gauge(value: Double(aqi), in: 0...500) {
								Text("AQI")
								.foregroundColor(aqiEnum.color)
							} currentValueLabel: {
								Text("AQI ")+Text("\(Int(aqi))")
									.foregroundColor(.gray)
							}
							.tint(gradient)
							.gaugeStyle(.accessoryLinear)
					Text(aqiEnum.description)
						.font(.caption)
				}
				.padding([.leading, .trailing])
			case .tile:
				IndexCompactWidget(systemImage: Aqi.symbolName(for: aqi), title: "AQI", value: aqi,
								   gradient: Aqi.gradient, category: aqiEnum.description, color: aqiEnum.color)
			}
		}
		.contentShape(Rectangle())
		.onTapGesture {
			isLegendOpen.toggle()
		}
		.accessibilityElement(children: .combine)
		.accessibilityLabel(String(localized: "Air quality index", comment: "VoiceOver: label for the air quality index gauge"))
		.accessibilityValue(Text("AQI \(aqi), \(aqiEnum.description)") + Text(", ") + Text(isLegendOpen ? String(localized: "Legend shown") : String(localized: "Legend hidden")))
		.accessibilityAddTraits(.isButton)
		.accessibilityAction {
			isLegendOpen.toggle()
		}
		.hostedPopover(isPresented: self.$isLegendOpen, arrowEdge: .bottom, content: {
			AQIScale()
				.presentationCompactAdaptation(.popover)
		})
	}
}

struct AirQualityIndex_Previews: PreviewProvider {
	static var previews: some View {
		VStack {
			Text(".pill")
				.font(.title2)
			HStack {
				AirQualityIndex(aqi: 6)
				AirQualityIndex(aqi: 51)
			}
			HStack {
				AirQualityIndex(aqi: 101)
				AirQualityIndex(aqi: 151)
			}
			HStack {
				AirQualityIndex(aqi: 201)
				AirQualityIndex(aqi: 351)
			}
			Text(".dot")
				.font(.title2)
			HStack {
				AirQualityIndex(aqi: 6, displayMode: .dot)
				AirQualityIndex(aqi: 51, displayMode: .dot)
				AirQualityIndex(aqi: 101, displayMode: .dot)
				AirQualityIndex(aqi: 201, displayMode: .dot)
				AirQualityIndex(aqi: 350, displayMode: .dot)
				AirQualityIndex(aqi: 351, displayMode: .dot)
			}
			Text(".text")
				.font(.title2)
			HStack {
				AirQualityIndex(aqi: 6, displayMode: .text)
				AirQualityIndex(aqi: 51, displayMode: .text)
				AirQualityIndex(aqi: 101, displayMode: .text)
			}
			HStack {
				AirQualityIndex(aqi: 201, displayMode: .text)
				AirQualityIndex(aqi: 350, displayMode: .text)
			}
				Text(".gauge")
				.font(.title2)
			HStack(alignment: .top) {
				AirQualityIndex(aqi: 6, displayMode: .gauge)
				AirQualityIndex(aqi: 51, displayMode: .gauge)
				AirQualityIndex(aqi: 101, displayMode: .gauge)
				AirQualityIndex(aqi: 151, displayMode: .gauge)
			}
			HStack(alignment: .top) {
				AirQualityIndex(aqi: 201, displayMode: .gauge)
				AirQualityIndex(aqi: 251, displayMode: .gauge)
				AirQualityIndex(aqi: 301, displayMode: .gauge)
				AirQualityIndex(aqi: 351, displayMode: .gauge)
			}
			HStack(alignment: .top) {
				AirQualityIndex(aqi: 401, displayMode: .gauge)
				AirQualityIndex(aqi: 500, displayMode: .gauge)
			}
			Text(".gradient")
				.font(.title2)
			AirQualityIndex(aqi: 6, displayMode: .gradient)
			AirQualityIndex(aqi: 51, displayMode: .gradient)
			AirQualityIndex(aqi: 101, displayMode: .gradient)
			AirQualityIndex(aqi: 201, displayMode: .gradient)
			AirQualityIndex(aqi: 351, displayMode: .gradient)
			AirQualityIndex(aqi: 401, displayMode: .gradient)
			AirQualityIndex(aqi: 500, displayMode: .gradient)

		}.previewLayout(.fixed(width: 300, height: 800))
	}
}
