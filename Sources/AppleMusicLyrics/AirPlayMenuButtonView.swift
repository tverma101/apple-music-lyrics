import SwiftUI

/// Controls the outputs owned by Music, whose audio does not play in this app.
struct AirPlayMenuButton: View {
    @ObservedObject var model: ImmersiveLyricsModel

    @State private var devices: [MusicAirPlayDevice]?
    @State private var errorMessage: String?
    @State private var isUpdating = false
    @State private var revision = 0

    var body: some View {
        let remoteOutput = devices?.contains { $0.selected && !$0.isComputer } == true
        Button {
            model.isAirPlayPickerOpen.toggle()
        } label: {
            Image(systemName: "airplayaudio")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(remoteOutput ? Color.accentColor : .white.opacity(0.85))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("AirPlay")
        .accessibilityLabel("AirPlay")
        .accessibilityValue(remoteOutput ? "External output selected" : "")
        .popover(isPresented: $model.isAirPlayPickerOpen, arrowEdge: .top) {
            picker
        }
        .task(id: model.isAirPlayPickerOpen) {
            let isOpen = model.isAirPlayPickerOpen
            await refresh(maxAge: isOpen ? 0 : 10)
            guard isOpen else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 4_000_000_000) }
                catch { return }
                await refresh(maxAge: 0)
            }
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Playback Outputs")
                    .font(.headline)
                Spacer()
                if isUpdating {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Updating outputs")
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let devices, !devices.isEmpty {
                let selectedCount = devices.filter(\.selected).count
                ViewThatFits(in: .vertical) {
                    outputRows(devices, selectedCount: selectedCount)
                    ScrollView {
                        outputRows(devices, selectedCount: selectedCount)
                    }
                    .frame(height: 260)
                }
                .frame(maxHeight: 260)
                .disabled(isUpdating)
            } else if errorMessage == nil {
                if devices == nil {
                    ProgressView("Finding available outputs…")
                        .controlSize(.small)
                } else {
                    Text("No audio outputs found.")
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
            Button("Open Music") {
                model.isAirPlayPickerOpen = false
                model.openMusic()
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 290, alignment: .leading)
    }

    private func outputRows(_ devices: [MusicAirPlayDevice], selectedCount: Int) -> some View {
        VStack(spacing: 9) {
            ForEach(devices) { device in
                AirPlayOutputRow(
                    device: device,
                    canDeselect: selectedCount > 1,
                    select: { selected in
                        update { try await model.setAirPlayDeviceSelected(id: device.id, selected: selected) }
                    },
                    setVolume: { volume in
                        update { try await model.setAirPlayDeviceVolume(id: device.id, volume: volume) }
                    }
                )
            }
        }
    }

    private func refresh(maxAge: TimeInterval) async {
        guard !Task.isCancelled, !isUpdating else { return }
        let requestedRevision = revision
        do {
            let fresh = try await model.fetchAirPlayDevices(maxAge: maxAge)
            guard !Task.isCancelled, revision == requestedRevision else { return }
            if devices != fresh { devices = fresh }
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, revision == requestedRevision else { return }
            devices = nil
            errorMessage = error is MusicExtrasService.AirPlayError
                ? error.localizedDescription : "Couldn’t read Music’s outputs."
        }
    }

    private func update(_ operation: @escaping () async throws -> [MusicAirPlayDevice]) {
        guard !isUpdating else { return }
        isUpdating = true
        revision &+= 1
        errorMessage = nil
        Task { @MainActor in
            defer { isUpdating = false }
            do {
                devices = try await operation()
            } catch {
                errorMessage = "Music couldn’t apply the change."
            }
        }
    }
}

private struct AirPlayOutputRow: View {
    let device: MusicAirPlayDevice
    let canDeselect: Bool
    let select: (Bool) -> Void
    let setVolume: (Int) -> Void
    @State private var volumeWhileEditing: Double?

    private static let computerName = Host.current().localizedName ?? "This Mac"
    private var displayName: String { device.isComputer ? Self.computerName : device.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                select(!device.selected)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .opacity(device.selected ? 1 : 0)
                        .frame(width: 12)
                    Image(systemName: symbol)
                        .frame(width: 18)
                    Text(displayName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(device.available ? .primary : .secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!device.available || (device.selected && !canDeselect))
            .help(device.available ? displayName : "\(displayName) is unavailable")
            .accessibilityLabel(displayName)
            .accessibilityValue(device.selected ? "Selected" : "Not selected")

            if device.selected, device.available, let volume = device.volume {
                Slider(value: Binding(
                    get: { volumeWhileEditing ?? Double(volume) },
                    set: { value in
                        if volumeWhileEditing != nil {
                            volumeWhileEditing = value
                        } else {
                            setVolume(Int(value))
                        }
                    }
                ), in: 0...100, step: 1) {
                    Text("Volume for \(displayName)")
                } onEditingChanged: { editing in
                    if editing {
                        volumeWhileEditing = Double(volume)
                    } else if let edited = volumeWhileEditing {
                        volumeWhileEditing = nil
                        if Int(edited) != volume { setVolume(Int(edited)) }
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 136)
                .padding(.leading, 37)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var symbol: String {
        switch device.kind {
        case "computer": return "laptopcomputer"
        case "homepod": return "homepod.fill"
        case "apple tv": return "appletv.fill"
        case "bluetooth device": return "headphones"
        case "tv": return "tv"
        default: return "hifispeaker.fill"
        }
    }
}
