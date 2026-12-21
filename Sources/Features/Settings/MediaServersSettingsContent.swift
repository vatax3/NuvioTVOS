import SwiftUI

/// Settings surface for personal media servers (Jellyfin, Emby, Plex) — port of upstream's
/// `MediaServersSettingsScreen`, `MediaServerSettingsScreen`, and `PlexSignInDialog`.
struct MediaServersSettingsContent: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(MediaServerStore.self) private var store

    @State private var addFlavor: MediaBrowserProvider.Flavor?
    @State private var showsPlexSignIn = false
    @State private var selectedServerId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
            SettingsCard(
                title: L10n.text("settings.media_servers.add", fallback: "Connect a media server"),
                footnote: L10n.text(
                    "settings.media_servers.add_footnote",
                    fallback: "Stream directly from your own Jellyfin, Emby, or Plex servers alongside Stremio addons."
                )
            ) {
                MediaServerActionRow(
                    title: L10n.text("settings.media_servers.add_jellyfin", fallback: "Add Jellyfin server"),
                    subtitle: L10n.text("settings.media_servers.add_jellyfin_sub", fallback: "Sign in with server URL, username and password"),
                    systemImage: "server.rack"
                ) {
                    addFlavor = .jellyfin
                }
                MediaServerActionRow(
                    title: L10n.text("settings.media_servers.add_emby", fallback: "Add Emby server"),
                    subtitle: L10n.text("settings.media_servers.add_emby_sub", fallback: "Sign in with server URL, username and password"),
                    systemImage: "server.rack"
                ) {
                    addFlavor = .emby
                }
                MediaServerActionRow(
                    title: L10n.text("settings.media_servers.add_plex", fallback: "Sign in to Plex"),
                    subtitle: L10n.text("settings.media_servers.add_plex_sub", fallback: "Link your Plex account via plex.tv/link"),
                    systemImage: "play.tv"
                ) {
                    showsPlexSignIn = true
                }
            }

            if !store.connections.isEmpty {
                SettingsCard(
                    title: L10n.text("settings.media_servers.connected", fallback: "Connected servers")
                ) {
                    ForEach(store.connections) { conn in
                        MediaServerActionRow(
                            title: conn.name,
                            subtitle: serverSubtitle(conn),
                            systemImage: conn.enabled ? "checkmark.circle.fill" : "pause.circle"
                        ) {
                            selectedServerId = conn.id
                        }
                    }
                }
            }
        }
        .sheet(item: $addFlavor) { flavor in
            MediaBrowserSignInSheet(flavor: flavor) {
                addFlavor = nil
            }
        }
        .sheet(isPresented: $showsPlexSignIn) {
            PlexSignInSheet {
                showsPlexSignIn = false
            }
        }
        .sheet(isPresented: Binding(
            get: { selectedServerId != nil },
            set: { if !$0 { selectedServerId = nil } }
        )) {
            if let id = selectedServerId, store.connection(id: id) != nil {
                MediaServerDetailSheet(connectionId: id) {
                    selectedServerId = nil
                }
            }
        }
    }

    private func serverSubtitle(_ conn: ServerConnection) -> String {
        let provider = store.providerDisplayName(conn.providerId)
        let libCount = conn.selectedLibraries.count
        let status = conn.enabled
            ? L10n.format("settings.media_servers.libraries_count", fallback: "%@ libraries", "\(libCount)")
            : L10n.text("settings.media_servers.disabled", fallback: "Disabled")
        return "\(provider) · \(conn.userName) · \(status)"
    }
}

extension MediaBrowserProvider.Flavor: Identifiable {
    var id: String { rawValue }
}

// MARK: - Jellyfin / Emby Sign-In Sheet

private struct MediaBrowserSignInSheet: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(MediaServerStore.self) private var store

    let flavor: MediaBrowserProvider.Flavor
    let onDismiss: () -> Void

    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private var providerName: String { flavor == .jellyfin ? "Jellyfin" : "Emby" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
                Text(L10n.format("settings.media_servers.signin_title", fallback: "Sign in to %@", providerName))
                    .nuvioText(NuvioTypography.headlineLarge)
                    .foregroundStyle(colors.textPrimary)

                TextField(
                    L10n.text("settings.media_servers.address_placeholder", fallback: "http://192.168.1.10:8096"),
                    text: $address
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField(
                    L10n.text("settings.media_servers.username_placeholder", fallback: "Username"),
                    text: $username
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                SecureField(
                    L10n.text("settings.media_servers.password_placeholder", fallback: "Password"),
                    text: $password
                )

                if let errorMessage {
                    Text(errorMessage)
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.error)
                }

                HStack(spacing: NuvioTheme.spacing.md) {
                    Button(action: submit) {
                        HStack(spacing: NuvioTheme.spacing.sm) {
                            if isSubmitting { ProgressView() }
                            Text(L10n.text("settings.media_servers.connect", fallback: "Connect"))
                        }
                        .nuvioText(NuvioTextStyles.button)
                        .padding(.horizontal, NuvioTheme.spacing.xl)
                        .frame(height: NuvioTheme.components.buttonHeight)
                    }
                    .buttonStyle(NuvioPillButtonStyle(emphasis: .primary))
                    .disabled(isSubmitting || address.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button(action: onDismiss) {
                        Text(L10n.text("common.cancel", fallback: "Cancel"))
                            .nuvioText(NuvioTextStyles.button)
                            .padding(.horizontal, NuvioTheme.spacing.xl)
                            .frame(height: NuvioTheme.components.buttonHeight)
                    }
                    .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
                }
            }
            .padding(NuvioTheme.spacing.xxl)
        }
        .background(colors.background.ignoresSafeArea())
    }

    private func submit() {
        guard !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task {
            do {
                _ = try await store.signInMediaBrowser(
                    flavor: flavor,
                    address: address,
                    username: username,
                    password: password
                )
                onDismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSubmitting = false
        }
    }
}

// MARK: - Plex PIN Sign-In & Server Discovery Sheet (`PlexSignInDialog.kt`)

private struct PlexSignInSheet: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(MediaServerStore.self) private var store

    let onDismiss: () -> Void

    @State private var pin: PlexPin?
    @State private var account: PlexAccountInfo?
    @State private var servers: [PlexDiscoveredServer] = []
    @State private var statusText: String?
    @State private var errorMessage: String?
    @State private var isLoading = false

    private let accountClient = PlexAccountClient()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
                Text(L10n.text("settings.media_servers.plex_title", fallback: "Sign in to Plex"))
                    .nuvioText(NuvioTypography.headlineLarge)
                    .foregroundStyle(colors.textPrimary)

                if let account, !servers.isEmpty {
                    Text(L10n.format("settings.media_servers.plex_pick_server", fallback: "Choose a server for %@", account.name))
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.textSecondary)

                    ForEach(servers) { server in
                        let addrPart = server.bestAddress.map { " · \($0)" } ?? ""
                        MediaServerActionRow(
                            title: server.name,
                            subtitle: server.reach.rawValue + addrPart,
                            systemImage: server.reach == .offline ? "wifi.slash" : "server.rack"
                        ) {
                            connect(server: server, account: account)
                        }
                        .disabled(server.bestAddress == nil || isLoading)
                    }
                } else if let pin {
                    Text(L10n.format("settings.media_servers.plex_visit", fallback: "Visit %@ and enter this code:", PlexAccountClient.linkPage))
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.textSecondary)

                    Text(pin.code)
                        .font(.system(size: dp(56), weight: .bold, design: .monospaced))
                        .foregroundStyle(colors.secondary)
                        .padding(.vertical, NuvioTheme.spacing.sm)

                    if let statusText {
                        HStack(spacing: NuvioTheme.spacing.sm) {
                            ProgressView()
                            Text(statusText)
                                .nuvioText(NuvioTextStyles.metadata)
                                .foregroundStyle(colors.textSecondary)
                        }
                    }
                } else if isLoading {
                    ProgressView()
                }

                if let errorMessage {
                    Text(errorMessage)
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.error)
                }

                Button(action: onDismiss) {
                    Text(L10n.text("common.cancel", fallback: "Cancel"))
                        .nuvioText(NuvioTextStyles.button)
                        .padding(.horizontal, NuvioTheme.spacing.xl)
                        .frame(height: NuvioTheme.components.buttonHeight)
                }
                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
            }
            .padding(NuvioTheme.spacing.xxl)
        }
        .background(colors.background.ignoresSafeArea())
        .task { await runPinFlow() }
    }

    private func runPinFlow() async {
        isLoading = true
        errorMessage = nil
        do {
            let started = try await accountClient.startPin()
            pin = started
            statusText = L10n.text("settings.media_servers.plex_waiting", fallback: "Waiting for Plex authorisation…")
            isLoading = false

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                switch try await accountClient.checkPin(started) {
                case .waiting:
                    continue
                case .expired:
                    errorMessage = L10n.text("settings.media_servers.plex_expired", fallback: "Code expired. Close and try again.")
                    statusText = nil
                    return
                case .linked(let token):
                    statusText = L10n.text("settings.media_servers.plex_discovering", fallback: "Finding your Plex servers…")
                    let info = try await accountClient.account(token: token)
                    let found = try await accountClient.discoverServers(token: token)
                    account = info
                    servers = found
                    statusText = nil
                    if found.isEmpty {
                        errorMessage = L10n.text("settings.media_servers.plex_none", fallback: "No Plex Media Servers found on this account.")
                    }
                    return
                }
            }
        } catch {
            isLoading = false
            statusText = nil
            errorMessage = error.localizedDescription
        }
    }

    private func connect(server: PlexDiscoveredServer, account: PlexAccountInfo) {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        Task {
            do {
                _ = try await store.addPlexServer(server: server, account: account)
                onDismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

// MARK: - Per-Server Detail Sheet (`MediaServerSettingsScreen.kt`)

private struct MediaServerDetailSheet: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(MediaServerStore.self) private var store

    let connectionId: String
    let onDismiss: () -> Void

    @State private var isRefreshing = false
    @State private var errorMessage: String?

    private var connection: ServerConnection? {
        store.connection(id: connectionId)
    }

    var body: some View {
        ScrollView {
            if let conn = connection {
                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
                    VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                        Text(conn.name)
                            .nuvioText(NuvioTypography.headlineLarge)
                            .foregroundStyle(colors.textPrimary)
                        Text("\(store.providerDisplayName(conn.providerId)) · \(conn.userName) · \(conn.address)")
                            .nuvioText(NuvioTextStyles.metadata)
                            .foregroundStyle(colors.textSecondary)
                    }

                    SettingsCard(title: L10n.text("settings.media_servers.general", fallback: "Server")) {
                        SettingsToggle(
                            title: L10n.text("settings.media_servers.enabled", fallback: "Enabled"),
                            isOn: Binding(
                                get: { conn.enabled },
                                set: { store.setEnabled($0, for: conn.id) }
                            )
                        )
                        SettingsToggle(
                            title: L10n.text("settings.media_servers.use_catalog_metadata", fallback: "Prefer server metadata"),
                            subtitle: L10n.text("settings.media_servers.use_catalog_metadata_sub", fallback: "Prioritise this server's streams when opening matching titles"),
                            isOn: Binding(
                                get: { conn.useCatalogMetadata },
                                set: { store.setUseCatalogMetadata($0, for: conn.id) }
                            )
                        )
                        SettingsToggle(
                            title: L10n.text("settings.media_servers.import_watch_state", fallback: "Import watch state"),
                            isOn: Binding(
                                get: { conn.importWatchState },
                                set: { store.setImportWatchState($0, for: conn.id) }
                            )
                        )
                    }

                    SettingsCard(title: L10n.text("settings.media_servers.libraries", fallback: "Libraries")) {
                        ForEach(conn.libraries) { lib in
                            SettingsToggle(
                                title: lib.name,
                                subtitle: lib.kind.rawValue.capitalized,
                                isOn: Binding(
                                    get: { lib.selected },
                                    set: { _ in store.toggleLibrary(connectionId: conn.id, libraryId: lib.id) }
                                )
                            )
                        }
                        MediaServerActionRow(
                            title: L10n.text("settings.media_servers.refresh_libraries", fallback: "Refresh libraries"),
                            systemImage: "arrow.clockwise"
                        ) {
                            refreshLibraries(conn.id)
                        }
                        .disabled(isRefreshing)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .nuvioText(NuvioTextStyles.bodyCompact)
                            .foregroundStyle(colors.error)
                    }

                    HStack(spacing: NuvioTheme.spacing.md) {
                        Button(action: {
                            store.removeConnection(id: conn.id)
                            onDismiss()
                        }) {
                            Text(L10n.text("settings.media_servers.remove", fallback: "Remove server"))
                                .nuvioText(NuvioTextStyles.button)
                                .foregroundStyle(colors.error)
                                .padding(.horizontal, NuvioTheme.spacing.xl)
                                .frame(height: NuvioTheme.components.buttonHeight)
                        }
                        .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))

                        Button(action: onDismiss) {
                            Text(L10n.text("common.done", fallback: "Done"))
                                .nuvioText(NuvioTextStyles.button)
                                .padding(.horizontal, NuvioTheme.spacing.xl)
                                .frame(height: NuvioTheme.components.buttonHeight)
                        }
                        .buttonStyle(NuvioPillButtonStyle(emphasis: .primary))
                    }
                }
                .padding(NuvioTheme.spacing.xxl)
            }
        }
        .background(colors.background.ignoresSafeArea())
    }

    private func refreshLibraries(_ id: String) {
        isRefreshing = true
        errorMessage = nil
        Task {
            do {
                try await store.refreshLibraries(for: id)
            } catch {
                errorMessage = error.localizedDescription
            }
            isRefreshing = false
        }
    }
}

private struct MediaServerActionRow: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SettingsRowContent(title: title, subtitle: subtitle, systemImage: systemImage) {
                Image(systemName: "chevron.right")
                    .foregroundStyle(colors.textTertiary)
            }
        }
        .buttonStyle(NuvioRowButtonStyle())
    }
}
