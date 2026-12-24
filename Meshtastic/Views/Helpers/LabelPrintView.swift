//
//  LabelPrintView.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 11/25/26.
//

import CoreBluetooth
import MeshtasticProtobufs
import SwiftUI

/// One kind of label the print sheet can make.
struct LabelTemplate: Identifiable {
	let id: String
	let name: String
	let previewDescription: String
	/// Whether the label can carry the radio's pairing PIN, so the sheet offers leaving it out.
	var offersPIN = false
	/// Draws the label for a printer model and a length in dots, or throws why it can't: in
	/// reading orientation for a model that draws along the feed, else across the head.
	let render: (_ model: LabelPrinterModel, _ lengthDots: Int, _ includingPIN: Bool) throws -> CGImage?
}

/// Prints a label on a Niimbot D110 or B1, or a Nelko P21, over Bluetooth: a preview, the kind of label when
/// there's a choice, the label length, the printer, and Print. Remembers the printer, its
/// model and the length. The preview is for the model last connected until a printer
/// connects. Share Contact prints a name tag with it, or a connect label for the connected
/// radio, and Share Channels a channel label.
struct LabelPrintView: View {
	let title: String
	let templates: [LabelTemplate]

	@StateObject private var printer = LabelPrinterLink()
	@AppStorage("nameTagLabelLengthMM") private var lengthMM = 40
	@AppStorage("nameTagPrinterID") private var printerID = ""
	@AppStorage("labelPrinterModel") private var modelName = LabelPrinterModel.d110.rawValue
	@State private var message: String?
	@State private var printed = false
	/// A roll query or a print is talking to the printer; Print waits for it.
	@State private var busy = false
	@State private var templateID: String
	@State private var includesPIN = true

	init(title: String, templates: [LabelTemplate]) {
		self.title = title
		self.templates = templates
		_templateID = State(initialValue: templates.first?.id ?? "")
	}

	var body: some View {
		NavigationStack {
			List {
				if templates.count > 1 {
					Section {
						Picker("Label", selection: $templateID) {
							ForEach(templates) { template in
								Text(template.name).tag(template.id)
							}
						}
						.pickerStyle(.segmented)
						.listRowBackground(Color.clear)
						.listRowInsets(EdgeInsets())
					}
				}
				Section {
					switch label {
					case .success(let image?):
						Image(decorative: image, scale: 1)
							.interpolation(.none)
							.resizable()
							.aspectRatio(contentMode: .fit)
							.overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.4)))
							.accessibilityLabel(Text(template.previewDescription))
					case .failure(let error):
						Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
							.foregroundStyle(.secondary)
					default:
						EmptyView()
					}
					if model.lengthsMM.count > 1 {
						// Bound to the length in use, so a remembered length this model doesn't offer
						// (40 mm from a D110 on a B1) shows as the one that prints.
						Picker("Label Length", selection: Binding(get: { length }, set: { lengthMM = $0 })) {
							ForEach(model.lengthsMM, id: \.self) { length in
								Text("\(length) mm", comment: "Label printing sheet: label length option, in millimeters").tag(length)
							}
						}
					}
					if template.offersPIN {
						Toggle("Include PIN", isOn: $includesPIN)
					}
				} footer: {
					VStack(alignment: .leading, spacing: 6) {
						if template.offersPIN && includesPIN {
							Text("Anyone who scans this label can pair with the radio. The PIN is only in the code, never printed as text.")
						}
						Text(model.stockDescription(lengthMM: length))
					}
				}

				Section("Printer") {
					switch printer.status {
					case .ready(let name), .printing(let name):
						Label(name, systemImage: "printer.fill")
					case .connecting(let name):
						Label("Connecting to \(name)…", systemImage: "printer")
					case .bluetoothOff:
						Label("Turn on Bluetooth to find the printer.", systemImage: "exclamationmark.triangle")
					default:
						if printer.found.isEmpty {
							Label("Searching… Turn the printer on and close the printer's own app.", systemImage: "magnifyingglass")
								.foregroundStyle(.secondary)
						}
						ForEach(printer.found, id: \.identifier) { peripheral in
							Button(peripheral.name ?? String(localized: "Printer")) {
								Task { await connect(peripheral) }
							}
						}
					}
				}

				Section {
					Button {
						Task { await printLabel() }
					} label: {
						if case .printing = printer.status {
							Label("Printing…", systemImage: "printer")
						} else if printed {
							Label("Print Another", systemImage: "printer")
						} else {
							Label("Print", systemImage: "printer")
						}
					}
					.disabled(!canPrint)
					if let message {
						Text(message)
							.foregroundStyle(.secondary)
					}
				}
			}
			.navigationTitle(title)
			.navigationBarTitleDisplayMode(.inline)
			.sheetCloseButton()
		}
		.task { await start() }
		.onChange(of: printer.status) { _, status in
			if case .ready(let name) = status {
				modelName = LabelPrinterModel(peripheralName: name).rawValue
				if model.language == .tspl {
					Task { await useLoadedRollLength() }
				}
			}
		}
		.onDisappear { printer.disconnect() }
	}

	private var model: LabelPrinterModel {
		LabelPrinterModel(rawValue: modelName) ?? .d110
	}

	/// The remembered length when this model offers it, else the model's first.
	private var length: Int {
		model.lengthsMM.contains(lengthMM) ? lengthMM : model.lengthsMM[0]
	}

	private var template: LabelTemplate {
		templates.first { $0.id == templateID } ?? templates[0]
	}

	private var label: Result<CGImage?, Error> {
		label(lengthMM: length)
	}

	private func label(lengthMM: Int) -> Result<CGImage?, Error> {
		Result { try template.render(model, NameTagRenderer.lengthDots(millimeters: lengthMM), includesPIN) }
	}

	private var canPrint: Bool {
		guard !busy, case .ready = printer.status, case .success(.some) = label else { return false }
		return true
	}

	/// Reconnects to the printer used last time, or searches for one.
	private func start() async {
		do {
			if let id = UUID(uuidString: printerID), try await printer.connect(identifier: id) {
				return
			}
		} catch is CancellationError {
			return
		} catch {
			// The remembered printer is off or out of range: look for any nearby.
		}
		do {
			try await printer.search()
		} catch {
			message = error.localizedDescription
		}
	}

	private func connect(_ peripheral: CBPeripheral) async {
		message = nil
		do {
			try await printer.connect(peripheral)
			printerID = peripheral.identifier.uuidString
		} catch is CancellationError {
			// The sheet closed while connecting.
		} catch {
			message = error.localizedDescription
			try? await printer.search()
		}
	}

	/// Picks the length of the roll a TSPL printer reports from its NFC tag, when the sheet
	/// offers that length.
	private func useLoadedRollLength() async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		guard let rollLength = await TSPLPrinter(link: printer).loadedRoll()?.lengthMM,
			  model.lengthsMM.contains(rollLength) else { return }
		lengthMM = rollLength
	}

	private func printLabel() async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		message = nil
		// One length for the bitmap and the job, whatever the picker does meanwhile.
		let jobLength = length
		guard case .success(let image?) = label(lengthMM: jobLength),
			  let bitmap = model.printsAlongFeed(lengthMM: jobLength)
				? LabelBitmap(readingOrientation: image, headDots: model.headDots)
				: LabelBitmap(acrossHead: image, headDots: model.headDots) else { return }
		do {
			switch model.language {
			case .niimbot:
				try await NiimbotPrinter(link: printer).printLabel(bitmap, minimumProtocolVersion: model.minimumProtocolVersion)
			case .tspl:
				let tspl = TSPLPrinter(link: printer)
				let roll = await tspl.loadedRoll()
				let setup = TSPLLabelSetup(widthMM: roll?.widthMM ?? 14, lengthMM: jobLength, gapMM: roll?.gapMM ?? 5)
				try await tspl.printLabel(bitmap, setup: setup)
			}
			printed = true
		} catch {
			message = error.localizedDescription
		}
	}
}

extension LabelPrintView {
	/// A node's contact as a name tag and, for the connected radio when a scan could reach
	/// it, a connect label as the other choice.
	init(nameTagFor node: NodeInfo, connect: ConnectLabelContent? = nil) {
		var templates = [LabelTemplate(
			id: "nameTag",
			name: String(localized: "Name Tag", comment: "Label printing sheet: the contact name tag label"),
			previewDescription: String(localized: "Name tag preview for \(node.user.longName)")
		) { model, length, _ in
			let content = NameTagContent(node: node)
			if model.drawsAlongFeed {
				return NameTagRenderer.image(for: content, lengthDots: length)
			}
			return BadgeRenderer.isBadge(lengthDots: length)
				? BadgeRenderer.image(for: content, lengthDots: length)
				: NameTagRenderer.cardImage(for: content)
		}]
		if let connect {
			templates.append(LabelTemplate(
				id: "connect",
				name: String(localized: "Scan to Connect", comment: "Label printing sheet: the connect label, which connects to the radio when scanned"),
				previewDescription: String(localized: "Connect label preview for \(node.user.longName)"),
				offersPIN: connect.hasPIN
			) { model, length, includingPIN in
				if !model.drawsAlongFeed && BadgeRenderer.isBadge(lengthDots: length) {
					return try BadgeRenderer.connectImage(for: connect, includingPIN: includingPIN, lengthDots: length)
				}
				try connect.checkQRFits(side: model.drawsAlongFeed ? NameTagRenderer.headDots : NameTagRenderer.cardQRPx, includingPIN: includingPIN)
				let content = connect.nameTag(includingPIN: includingPIN)
				let header = String(localized: "SCAN TO CONNECT", comment: "Printed connect label header")
				return model.drawsAlongFeed
					? NameTagRenderer.image(for: content, lengthDots: length, header: header, footers: connect.compactFooters(includingPIN: includingPIN))
					: NameTagRenderer.cardImage(for: content, header: header, footers: connect.transportLines(includingPIN: includingPIN))
			})
		}
		self.init(title: String(localized: "Print Name Tag"), templates: templates)
	}

	/// Shared channels as a label anyone can scan to join.
	init(channelLabelFor content: ChannelLabelContent) {
		self.init(title: String(localized: "Print Channel Label"), templates: [LabelTemplate(
			id: "channel",
			name: content.title,
			previewDescription: String(localized: "Channel label preview for \(content.title)")
		) { model, length, _ in
			if model.drawsAlongFeed {
				return try ChannelLabelRenderer.image(for: content, lengthDots: length)
			}
			return BadgeRenderer.isBadge(lengthDots: length)
				? try BadgeRenderer.channelImage(for: content, lengthDots: length)
				: try ChannelLabelRenderer.cardImage(for: content)
		}])
	}
}
