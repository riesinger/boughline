import PhotosUI
import SwiftUI

/// The signed-in user, with Home Assistant's Settings and Profile pages and Boughline's connection settings.
struct ProfileView: View {
    let model: HomeModel
    let store: LovelaceStore
    let wifi: HomeWiFiAccess
    /// Opens a Home Assistant page in the web frontend.
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showsConnection = false
    @State private var photo: PhotosPickerItem?
    @State private var wallpaperError: String?
    @Environment(WallpaperStore.self) private var wallpaper

    private var settingsPanel: HomeAssistantPanel? {
        store.panels.first { $0.urlPath == "config" && ($0.requireAdmin != true || store.user?.isAdmin == true) }
    }

    private var profilePanel: HomeAssistantPanel? {
        store.panels.first { $0.urlPath == "profile" }
    }

    private var name: String? {
        store.person.map(\.name) ?? store.user?.name
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        EntityPicture(model: model, path: store.person?.picturePath, size: 80) {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable()
                                .foregroundStyle(.secondary)
                        }
                        if let name {
                            Text(verbatim: name)
                                .font(.title2.bold())
                                .multilineTextAlignment(.center)
                        }
                        if store.user?.isAdmin == true {
                            Text("Administrator")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .accessibilityElement(children: .combine)
                }
                if settingsPanel != nil || profilePanel != nil {
                    Section("Home Assistant") {
                        if let settingsPanel {
                            row(settingsPanel.displayTitle, systemImage: settingsPanel.symbol) { open("/config") }
                                .accessibilityIdentifier("profile-settings")
                        }
                        if profilePanel != nil {
                            row(String(localized: "Profile settings"), systemImage: "person.crop.circle") { open("/profile") }
                                .accessibilityIdentifier("profile-preferences")
                        }
                    }
                }
                Section {
                    let hasWallpaper = wallpaper.image != nil
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label {
                            Text(hasWallpaper ? "Change wallpaper" : "Choose wallpaper").foregroundStyle(Color.primary)
                        } icon: {
                            Image(systemName: "photo")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .overlay(alignment: .trailing) { wallpaperThumbnail }
                    .accessibilityIdentifier("choose-wallpaper")
                    if wallpaper.image != nil {
                        Button("Remove wallpaper", role: .destructive) { wallpaper.remove() }
                    }
                } header: {
                    Text("Wallpaper")
                } footer: {
                    Text("Shown behind your dashboards on this device. Views with a background image in Home Assistant show that instead.")
                }
                Section {
                    row(String(localized: "Connection settings"), systemImage: "network") { showsConnection = true }
                }
            }
            .sheet(isPresented: $showsConnection) { ConnectionView(model: model, wifi: wifi) }
            .task(id: photo) {
                guard let photo else { return }
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self) else { return }
                    try await wallpaper.set(data)
                } catch {
                    wallpaperError = error.localizedDescription
                }
                self.photo = nil
            }
            .alert("Couldn’t use this photo", isPresented: Binding(get: { wallpaperError != nil },
                                                                     set: { if !$0 { wallpaperError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(wallpaperError ?? "")
            }
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private var wallpaperThumbnail: some View {
        Group {
            if let image = wallpaper.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 28, height: 40)
                    .clipShape(.rect(cornerRadius: 6))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func row(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title).foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: systemImage)
                }
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
    }
}
