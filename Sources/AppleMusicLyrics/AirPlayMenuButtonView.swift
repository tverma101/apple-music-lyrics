import AppKit
import SwiftUI

/// Music-style output control. The button stays small in the player chrome;
/// choosing outputs uses a real menu anchored at the click instead of a large
/// custom panel.
struct AirPlayMenuButton: View {
    @ObservedObject var model: ImmersiveLyricsModel
    @State private var devices: [MusicAirPlayDevice] = []
    @State private var openingMenu = false
    @State private var errorMessage: String?

    var body: some View {
        let remoteOutput = devices.contains { $0.selected && !$0.isComputer }
        Button {
            openMenu()
        } label: {
            Image(systemName: "airplayaudio")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(remoteOutput ? Color.accentColor : .white.opacity(0.85))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("AirPlay")
        .accessibilityLabel("AirPlay")
        .accessibilityValue(remoteOutput ? "External output selected" : "")
        .task {
            if let initial = try? await model.fetchAirPlayDevices(maxAge: 10),
               !openingMenu, !Task.isCancelled {
                devices = initial
            }
        }
        .alert("AirPlay", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func openMenu() {
        guard !openingMenu else { return }
        openingMenu = true
        let position = NSEvent.mouseLocation
        Task { @MainActor in
            defer { openingMenu = false }
            do {
                devices = try await model.fetchAirPlayDevices(maxAge: 0)
                guard model.isActive else { return }
                AirPlayNativeMenuController.show(model: model, devices: devices, at: position) { result in
                    switch result {
                    case .success(let updated): devices = updated
                    case .failure(let error): errorMessage = error.localizedDescription
                    }
                }
            } catch {
                if model.isActive { errorMessage = error.localizedDescription }
            }
        }
    }
}

@MainActor
private final class AirPlayNativeMenuController: NSObject, NSMenuDelegate {
    private static var active: AirPlayNativeMenuController?

    private unowned let model: ImmersiveLyricsModel
    private let devices: [MusicAirPlayDevice]
    private let onChange: (Result<[MusicAirPlayDevice], Error>) -> Void

    init(
        model: ImmersiveLyricsModel,
        devices: [MusicAirPlayDevice],
        onChange: @escaping (Result<[MusicAirPlayDevice], Error>) -> Void
    ) {
        self.model = model
        self.devices = devices
        self.onChange = onChange
    }

    static func show(
        model: ImmersiveLyricsModel,
        devices: [MusicAirPlayDevice],
        at position: NSPoint,
        onChange: @escaping (Result<[MusicAirPlayDevice], Error>) -> Void
    ) {
        let controller = AirPlayNativeMenuController(model: model, devices: devices, onChange: onChange)
        active = controller
        controller.show(at: position)
        active = nil
    }

    private func show(at position: NSPoint) {
        let menu = makeMenu()
        model.isAirPlayPickerOpen = true
        menu.popUp(positioning: nil, at: position, in: nil)
        if model.isAirPlayPickerOpen { model.isAirPlayPickerOpen = false }
    }

    func menuDidClose(_ menu: NSMenu) {
        model.isAirPlayPickerOpen = false
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)

        guard !devices.isEmpty else {
            let item = NSMenuItem(title: "No audio outputs available", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return menu
        }

        let selectedCount = devices.filter(\.selected).count
        for device in devices {
            let item = NSMenuItem()
            item.view = AirPlayOutputMenuItemView(
                device: device,
                canDeselect: selectedCount > 1,
                toggle: { [weak self] in self?.toggle(device) },
                volume: { [weak self] volume in self?.setVolume(volume, for: device) }
            )
            menu.addItem(item)
        }
        return menu
    }

    private func toggle(_ device: MusicAirPlayDevice) {
        perform { [model] in
            try await model.setAirPlayDeviceSelected(id: device.id, selected: !device.selected)
        }
    }

    private func setVolume(_ volume: Int, for device: MusicAirPlayDevice) {
        perform { [model] in
            try await model.setAirPlayDeviceVolume(id: device.id, volume: volume)
        }
    }

    private func perform(_ operation: @escaping () async throws -> [MusicAirPlayDevice]) {
        Task { [onChange] in
            do {
                onChange(.success(try await operation()))
            } catch {
                onChange(.failure(error))
            }
        }
    }
}

/// One output row in the native menu: tick box, device icon/name, and a
/// compact volume slider only while that output is selected.
private final class AirPlayOutputMenuItemView: NSView {
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private var volumeSlider: NSSlider?

    init(
        device: MusicAirPlayDevice,
        canDeselect: Bool,
        toggle: @escaping () -> Void,
        volume: @escaping (Int) -> Void
    ) {
        self.toggle = toggle
        self.volume = volume
        super.init(frame: NSRect(x: 0, y: 0, width: 224, height: device.selected && device.volume != nil ? 51 : 28))

        checkbox.state = device.selected ? .on : .off
        checkbox.controlSize = .small
        checkbox.target = self
        checkbox.action = #selector(toggleOutput)
        checkbox.isEnabled = device.available && (!device.selected || canDeselect)
        checkbox.frame = NSRect(x: 10, y: bounds.height - 22, width: 16, height: 16)

        iconView.image = NSImage(
            systemSymbolName: AirPlayMenuButtonPresenter.symbol(for: device),
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        iconView.contentTintColor = device.available ? .labelColor : .disabledControlTextColor
        iconView.frame = NSRect(x: 35, y: bounds.height - 21, width: 15, height: 15)

        nameLabel.stringValue = AirPlayMenuButtonPresenter.displayName(device)
        nameLabel.font = .menuFont(ofSize: 13)
        nameLabel.textColor = device.available ? .labelColor : .disabledControlTextColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.frame = NSRect(x: 56, y: bounds.height - 23, width: 158, height: 18)

        addSubview(checkbox)
        addSubview(iconView)
        addSubview(nameLabel)

        if device.selected, device.available, let deviceVolume = device.volume {
            let slider = NSSlider(value: Double(deviceVolume), minValue: 0, maxValue: 100, target: self, action: #selector(changeVolume))
            slider.controlSize = .small
            slider.isContinuous = false
            slider.frame = NSRect(x: 56, y: 4, width: 136, height: 20)
            volumeSlider = slider
            addSubview(slider)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var toggle: () -> Void
    private var volume: (Int) -> Void

    @objc private func toggleOutput() { toggle() }

    @objc private func changeVolume() {
        guard let volumeSlider else { return }
        volume(Int(volumeSlider.doubleValue.rounded()))
    }
}

private enum AirPlayMenuButtonPresenter {
    static func displayName(_ device: MusicAirPlayDevice) -> String {
        device.isComputer ? Host.current().localizedName ?? "This Mac" : device.name
    }

    static func symbol(for device: MusicAirPlayDevice) -> String {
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
