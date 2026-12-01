import AppIntents
import Foundation
import HomeKit
import WidgetKit

enum LightingStatusStore {
    static let suiteName = "group.se.hemma.shared"
    static func key(kind: String, name: String) -> String { "\(kind):\(name)" }

    static func save(_ value: Bool, kind: String, name: String) {
        UserDefaults(suiteName: suiteName)?.set(value, forKey: key(kind: kind, name: name))
    }

    static func value(kind: String, name: String) -> Bool? {
        UserDefaults(suiteName: suiteName)?.object(forKey: key(kind: kind, name: name)) as? Bool
    }

    static func remove(kind: String, name: String) {
        UserDefaults(suiteName: suiteName)?.removeObject(forKey: key(kind: kind, name: name))
    }
}

struct ToggleWidgetLightIntent: AppIntent {
    static var title: LocalizedStringResource = "Växla belysning"
    static var description = IntentDescription("Tänder eller släcker en lampa eller all belysning i ett rum.")
    static var openAppWhenRun = false

    @Parameter(title: "Typ") var kind: String
    @Parameter(title: "Namn") var name: String

    init() {
        kind = "device"
        name = ""
    }

    init(kind: String, name: String) {
        self.kind = kind
        self.name = name
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await WidgetHomeKitController.shared.toggle(kind: kind, name: name)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

@MainActor
private final class WidgetHomeKitController: NSObject, HMHomeManagerDelegate {
    static let shared = WidgetHomeKitController()
    private let manager = HMHomeManager()
    private var isReady = false
    private var readyWaiters: [CheckedContinuation<Void, Error>] = []

    private override init() {
        super.init()
        manager.delegate = self
    }

    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        isReady = true
        let waiters = readyWaiters
        readyWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func toggle(kind: String, name: String) async throws {
        try await waitUntilReady()
        guard manager.authorizationStatus.contains(.authorized) else {
            throw WidgetLightingError.notAuthorized
        }

        let homes = manager.homes
        // Name-based widget keys are safe only when a name resolves to one object.
        // Leave ambiguous keys untouched rather than letting iteration order win.
        let allAccessories = homes.flatMap(\.accessories)
        for accessory in allAccessories where accessory.services.contains(where: { $0.serviceType == HMServiceTypeLightbulb }) {
            let sameNameCount = allAccessories.filter {
                $0.services.contains(where: { $0.serviceType == HMServiceTypeLightbulb }) &&
                $0.name.localizedCaseInsensitiveCompare(accessory.name) == .orderedSame
            }.count
            guard sameNameCount == 1 else {
                LightingStatusStore.remove(kind: "device", name: accessory.name)
                continue
            }
            guard let state = powerCharacteristic(for: accessory)?.value as? Bool else {
                LightingStatusStore.remove(kind: "device", name: accessory.name)
                continue
            }
            LightingStatusStore.save(state, kind: "device", name: accessory.name)
        }

        let allRooms = homes.flatMap(\.rooms)
        for room in allRooms {
            let sameNameCount = allRooms.filter {
                $0.name.localizedCaseInsensitiveCompare(room.name) == .orderedSame
            }.count
            guard sameNameCount == 1 else {
                LightingStatusStore.remove(kind: "room", name: room.name)
                continue
            }
            let lights = room.accessories.filter {
                $0.services.contains { $0.serviceType == HMServiceTypeLightbulb }
            }
            guard !lights.isEmpty else { continue }
            let states = lights.compactMap { powerCharacteristic(for: $0)?.value as? Bool }
            // A room snapshot is meaningful only when every light has a known state.
            guard states.count == lights.count else {
                LightingStatusStore.remove(kind: "room", name: room.name)
                continue
            }
            LightingStatusStore.save(states.allSatisfy { $0 }, kind: "room", name: room.name)
        }

        if kind == "device" {
            let matches = homes.flatMap(\.accessories).filter {
                $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame &&
                $0.services.contains { $0.serviceType == HMServiceTypeLightbulb }
            }
            guard !matches.isEmpty else { throw WidgetLightingError.notFound(name) }
            guard matches.count == 1, let accessory = matches.first else {
                throw WidgetLightingError.ambiguousDevice(name)
            }
            let confirmedState = try await toggle(accessory)
            LightingStatusStore.save(confirmedState, kind: "device", name: accessory.name)
            return
        }

        guard kind == "room" else { throw WidgetLightingError.notFound(name) }
        let matchingRooms = homes.flatMap(\.rooms).filter {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
        guard !matchingRooms.isEmpty else { throw WidgetLightingError.notFound(name) }
        guard matchingRooms.count == 1, let room = matchingRooms.first else {
            throw WidgetLightingError.ambiguousRoom(name)
        }

        let lights = room.accessories.filter {
            $0.services.contains { $0.serviceType == HMServiceTypeLightbulb }
        }
        guard !lights.isEmpty else { throw WidgetLightingError.noLights(name) }

        // Every device status is keyed by name in the shared widget store.
        // Reject duplicate names before a bulk command can create ambiguous snapshots.
        let allLights = homes.flatMap(\.accessories).filter {
            $0.services.contains { $0.serviceType == HMServiceTypeLightbulb }
        }
        for light in lights {
            let sameNameCount = allLights.filter {
                $0.name.localizedCaseInsensitiveCompare(light.name) == .orderedSame
            }.count
            guard sameNameCount == 1 else { throw WidgetLightingError.ambiguousDevice(light.name) }
        }

        // Validate the entire room before issuing writes. Never silently skip an
        // unreachable light and then claim that the whole room changed.
        for light in lights {
            guard light.isReachable,
                  let characteristic = powerCharacteristic(for: light),
                  characteristic.value as? Bool != nil else {
                throw WidgetLightingError.unavailable(light.name)
            }
        }

        let turnOn = !lights.allSatisfy {
            powerCharacteristic(for: $0)?.value as? Bool == true
        }

        for light in lights {
            do {
                try await write(turnOn, to: light)
                // Persist only states acknowledged by HomeKit.
                LightingStatusStore.save(turnOn, kind: "device", name: light.name)
            } catch {
                // Earlier lights may already have changed. Rebuild the room's
                // all-on snapshot from the last individually confirmed states.
                refreshRoomSnapshot(room: room, lights: lights)
                throw error
            }
        }

        LightingStatusStore.save(turnOn, kind: "room", name: room.name)
    }

    private func refreshRoomSnapshot(room: HMRoom, lights: [HMAccessory]) {
        let states = lights.compactMap {
            LightingStatusStore.value(kind: "device", name: $0.name)
        }
        guard states.count == lights.count else { return }
        LightingStatusStore.save(states.allSatisfy { $0 }, kind: "room", name: room.name)
    }

    private func waitUntilReady() async throws {
        if isReady { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            readyWaiters.append(continuation)
        }
    }

    /// Returns the requested state only after HomeKit acknowledges the write.
    /// Never infer "off" from a missing or stale characteristic value.
    private func toggle(_ accessory: HMAccessory) async throws -> Bool {
        guard accessory.isReachable, let characteristic = powerCharacteristic(for: accessory),
              let current = characteristic.value as? Bool else {
            throw WidgetLightingError.unavailable(accessory.name)
        }
        let targetState = !current
        try await write(targetState, to: accessory)
        return targetState
    }

    private func powerCharacteristic(for accessory: HMAccessory) -> HMCharacteristic? {
        accessory.services
            .filter { $0.serviceType == HMServiceTypeLightbulb }
            .flatMap(\.characteristics)
            .first { $0.characteristicType == HMCharacteristicTypePowerState }
    }

    private func write(_ value: Bool, to accessory: HMAccessory) async throws {
        guard accessory.isReachable, let characteristic = powerCharacteristic(for: accessory) else {
            throw WidgetLightingError.unavailable(accessory.name)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            characteristic.writeValue(value) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
}

private enum WidgetLightingError: LocalizedError {
    case notAuthorized
    case notFound(String)
    case ambiguousDevice(String)
    case ambiguousRoom(String)
    case noLights(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "HEMMA saknar behörighet till Apple Hem. Öppna appen och kontrollera HomeKit-åtkomsten."
        case .notFound(let name): return "Hittar ingen lampa eller inget rum med namnet \(name)."
        case .ambiguousDevice(let name): return "Flera lampor heter \(name). Byt namn så att widgeten kan välja rätt lampa."
        case .ambiguousRoom(let name): return "Flera rum heter \(name). Byt namn så att widgeten kan välja rätt rum."
        case .noLights(let name): return "Det finns inga lampor i rummet \(name)."
        case .unavailable(let name): return "\(name) kan inte nås eller saknar strömbrytare."
        }
    }
}
