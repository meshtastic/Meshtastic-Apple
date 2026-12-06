//
//  AQIScale.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 12/6/26.
//

import SwiftUI

/// The AQI categories and their colors, shown when the AQI gauge is tapped.
struct AQIScale: View {

	var body: some View {
		VStack(alignment: .leading) {
			Text("Air Quality Index (AQI)")
				.font(.title3)
			ForEach(Aqi.allCases) { aqi in
				HStack {
					RoundedRectangle(cornerRadius: 5)
						.fill(aqi.color)
						.frame(width: 30, height: 20)
					Text(aqi.description)
						.font(.callout)
				}
			}
		}
		.padding()
	}
}

#Preview {
	AQIScale()
}
