import CoreLocation
import Foundation
import NetworkExtension
import Observation

struct RemoteAccess: Codable, Equatable, Sendable {
    let url: URL
    let homeWiFi: String
    var preferRemoteWithoutWiFi: Bool?

    init?(address: String, homeWiFi: String) throws {
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        url = try ServerAddress.parse(address)
        guard url.scheme == "https" else { throw HomeAssistantError.httpsRequired }
        self.homeWiFi = homeWiFi
    }
}

enum RemoteAccessError: LocalizedError {
    case unavailableWiFi

    var errorDescription: String? {
        switch self {
        case .unavailableWiFi: String(localized: "Join your home Wi-Fi and allow Precise Location to read its name.")
        }
    }
}

@MainActor @Observable
final class HomeWiFiAccess: NSObject, CLLocationManagerDelegate {
    private let location = CLLocationManager()
    private(set) var hasPreciseAccess = false
    private(set) var canRequestAccess = false

    override init() {
        super.init()
        location.delegate = self
        updateAuthorization()
    }

    func requestAccess() {
        location.requestWhenInUseAuthorization()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in updateAuthorization() }
    }

    private func updateAuthorization() {
        let status = location.authorizationStatus
        canRequestAccess = status == .notDetermined
        hasPreciseAccess = (status == .authorizedWhenInUse || status == .authorizedAlways)
            && location.accuracyAuthorization == .fullAccuracy
    }

    func currentName() async -> String? {
        await NEHotspotNetwork.fetchCurrent()?.ssid
    }
}
