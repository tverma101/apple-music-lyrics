import Foundation
import XCTest
@testable import AppleMusicLyrics

final class AirPlayDeviceTests: XCTestCase {
    func testParsesDuplicateNamesByIDAndKeepsAudioOutputs() {
        let name = "Bedroom\nSpeaker\u{1F}"
        let response = list([
            route(id: 0, name: "Computer", kind: "computer", volume: nil),
            route(id: 41, name: name, kind: "HomePod", selected: true, volume: 45),
            route(id: 42, name: name, kind: "HomePod", available: false, volume: 120),
            route(id: 43, name: "Display", kind: "TV", supportsAudio: false, volume: 100),
            list([NSAppleEventDescriptor(string: "Incomplete")])
        ])
        let devices = MusicExtrasService.parseAirPlayDevices(response)
        XCTAssertEqual(devices, [
            MusicAirPlayDevice(id: 0, name: "Computer", kind: "computer", selected: false, available: true, volume: nil),
            MusicAirPlayDevice(id: 41, name: name, kind: "homepod", selected: true, available: true, volume: 45),
            MusicAirPlayDevice(id: 42, name: name, kind: "homepod", selected: false, available: false, volume: nil)
        ])
    }

    func testAirPlayScriptsCompileWithInstalledMusicTerminology() throws {
        for source in [
            MusicExtrasService.airPlaySource,
            MusicExtrasService.airPlaySelectionSource(id: 41, selected: true),
            MusicExtrasService.airPlaySelectionSource(id: 41, selected: false),
            MusicExtrasService.airPlayVolumeSource(id: 41, volume: 50)
        ] {
            let script = try XCTUnwrap(NSAppleScript(source: source))
            var error: NSDictionary?
            XCTAssertTrue(script.compileAndReturnError(&error), String(describing: error))
        }
    }

    private func route(
        id: Int32, name: String, kind: String, selected: Bool = false,
        available: Bool = true, supportsAudio: Bool = true, volume: Int32?
    ) -> NSAppleEventDescriptor {
        list([
            NSAppleEventDescriptor(int32: id),
            NSAppleEventDescriptor(string: name),
            NSAppleEventDescriptor(string: kind),
            NSAppleEventDescriptor(boolean: selected),
            NSAppleEventDescriptor(boolean: available),
            NSAppleEventDescriptor(boolean: supportsAudio),
            volume.map(NSAppleEventDescriptor.init(int32:)) ?? NSAppleEventDescriptor(typeCode: 0x6D736E67)
        ])
    }

    private func list(_ fields: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
        let descriptor = NSAppleEventDescriptor.list()
        for (index, field) in fields.enumerated() {
            descriptor.insert(field, at: index + 1)
        }
        return descriptor
    }
}
