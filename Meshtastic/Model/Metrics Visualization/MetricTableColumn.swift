//
//  SeriesConfigurationEntry.swift
//  Meshtastic
//
//  Created by Jake Bordens on 12/7/24.
//

import Charts
import OSLog
import SwiftUI

// MetricsTableColumn stores metadata about an attribute in TelemetryEntity.
// Given a keypath, this class holds information about how to render the attrbute in
// the table.  MetricsTableColumn objects are collected in a MetricsColumnList
class MetricsTableColumn: ObservableObject {
	// Uniquely identify this column for presistance and iteration
	// Recommend using CoreData Attribute Name on TelemetryEntity
	let id: String

	// Heading for wider tables
	let name: String

	// Heading for space-constrained tables
	let abbreviatedName: String

	// Minimum/maximum grid width for this column
	let minWidth: CGFloat?
	let maxWidth: CGFloat?

	// Recommended spacing, may be overridden
	let spacing: CGFloat
	// Should this column appear in the table

	var visible: Bool

	// Closure to render the table cell
	let tableBodyClosure: (MetricsTableColumn, TelemetryEntity) -> AnyView?

	// Whether a reading has a value for this column, so a column no reading fills can be left out
	let hasValueClosure: (TelemetryEntity) -> Bool

	// Main initializer, for a value read from a TelemetryEntity attribute
	convenience init<Value, TableContent: View>(
		id: String,
		keyPath: KeyPath<TelemetryEntity, Value>,
		name: String,
		abbreviatedName: String,
		minWidth: CGFloat? = nil,
		maxWidth: CGFloat? = nil,
		spacing: CGFloat = 0.1,
		visible: Bool = true,
		@ViewBuilder tableBody: @escaping (MetricsTableColumn, Value) -> TableContent?
	) {
		self.init(
			id: id,
			value: { $0[keyPath: keyPath] },
			name: name,
			abbreviatedName: abbreviatedName,
			minWidth: minWidth,
			maxWidth: maxWidth,
			spacing: spacing,
			visible: visible,
			tableBody: tableBody
		)
	}

	// For a value worked out from a reading rather than stored on it
	init<Value, TableContent: View>(
		id: String,
		value: @escaping (TelemetryEntity) -> Value,
		name: String,
		abbreviatedName: String,
		minWidth: CGFloat? = nil,
		maxWidth: CGFloat? = nil,
		spacing: CGFloat = 0.1,
		visible: Bool = true,
		@ViewBuilder tableBody: @escaping (MetricsTableColumn, Value) -> TableContent?
	) {
		self.id = id
		self.name = name
		self.abbreviatedName = abbreviatedName
		self.minWidth = minWidth
		self.maxWidth = maxWidth
		self.spacing = spacing
		self.visible = visible
		self.tableBodyClosure = { config, entity in
			AnyView(tableBody(config, value(entity)))
		}
		self.hasValueClosure = { entity in
			!((value(entity) as? any OptionalValue)?.isNone ?? false)
		}
	}

	var gridItemSize: GridItem.Size {
		if let minWidth, let maxWidth {
			return .flexible(minimum: minWidth, maximum: maxWidth)
		}
		return .flexible()
	}

	func body(_ te: TelemetryEntity) -> AnyView? {
		return tableBodyClosure(self, te)
	}

	func hasValue(_ te: TelemetryEntity) -> Bool {
		hasValueClosure(te)
	}
}

/// Lets a column read through any optional keypath to tell whether a reading left it out.
private protocol OptionalValue {
	var isNone: Bool { get }
}

extension Optional: OptionalValue {
	fileprivate var isNone: Bool { self == nil }
}

extension MetricsTableColumn: Identifiable, Hashable {
	static func == (lhs: MetricsTableColumn, rhs: MetricsTableColumn) -> Bool {
		lhs.id == rhs.id
	}

	func hash(into hasher: inout Hasher) {
		hasher.combine(id)
	}
}

/// Wide or narrow cell content from the width available now. Both iPhone Duo
/// displays report the phone idiom, so a pad check never sees the open display.
struct MetricsColumnWidth<Regular: View, Compact: View>: View {
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@ViewBuilder var regular: () -> Regular
	@ViewBuilder var compact: () -> Compact

	var body: some View {
		if horizontalSizeClass == .regular {
			regular()
		} else {
			compact()
		}
	}
}
