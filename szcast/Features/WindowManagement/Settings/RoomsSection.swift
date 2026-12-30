import SwiftUI

/// The room library, inside the Window Management pane: rooms tile with its gap and its grant.
struct RoomsSection: View {
    @Environment(RoomStore.self) private var store
    @Environment(RoomCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        DashboardSettingsCard(
            anchor: .windowManagementRooms,
            trailingText: store.rooms.isEmpty ? nil : "\(store.rooms.count)"
        ) {
            DashboardLabeledRow {
                SettingsRowTitle(.windowManagementRooms, "Show rooms in launcher")
                    .dashboardFont(size: settings.settingsRowTitleFontSize, weight: .medium)
                    .foregroundStyle(DashboardPalette.ink)
            } control: {
                Toggle("", isOn: $settings.windowRoomsShowInLauncher)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(DashboardPalette.switchTint)
            }

            DashboardDivider()

            if store.rooms.isEmpty {
                Text("Save a project's windows as a room, then walk into it with one shortcut.")
                    .dashboardFont(size: 13)
                    .foregroundStyle(DashboardPalette.muted)
            } else {
                ForEach(Array(store.rooms.enumerated()), id: \.element.id) { index, room in
                    if index > 0 {
                        DashboardDivider()
                    }
                    RoomSettingsRow(room: room, showsInLauncher: settings.windowRoomsShowInLauncher)
                }
            }

            DashboardDivider()

            Button {
                coordinator.createRoom()
            } label: {
                SettingsRowTitle(.windowManagementRooms, "New Room")
            }
            .buttonStyle(.brandPrimary(compact: true))
        }
    }
}

private struct RoomSettingsRow: View {
    let room: Room
    let showsInLauncher: Bool

    @Environment(RoomCoordinator.self) private var coordinator
    @Environment(VisibilityStore.self) private var visibility

    private var subtitle: String {
        "\(room.summary) · \(coordinator.layout(of: room).title)"
    }

    var body: some View {
        let entry = AppEntry(room)
        let isVisible = visibility.isItemVisible(entry)
        SettingsRow(title: room.name, subtitle: subtitle, anchor: .windowManagementRooms) {
            SymbolImage(name: Room.sfSymbol, size: 13)
        } trailing: {
            AliasField(entry: entry)
                .settingsEnabled(showsInLauncher && isVisible)

            ShortcutRecorder(action: .windowRoom(id: room.id))

            Button {
                coordinator.enterRoom(id: room.id)
            } label: {
                Image(systemName: "play")
            }
            .buttonStyle(.plain)
            .help("Enter this room")
            .accessibilityLabel("Enter \(room.name)")

            Button {
                coordinator.editWindows(of: room)
            } label: {
                Image(systemName: "macwindow.badge.plus")
            }
            .buttonStyle(.plain)
            .help("Choose its windows")
            .accessibilityLabel("Choose windows for \(room.name)")

            Button {
                coordinator.deleteRoom(room)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(Theme.Colors.destructive)
            }
            .buttonStyle(.plain)
            .help("Delete")
            .accessibilityLabel("Delete \(room.name)")

            Toggle(
                "", isOn: Binding(get: { isVisible }, set: { visibility.setItemVisible($0, for: entry) })
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .tint(DashboardPalette.switchTint)
            .launcherVisibilityHelp()
            .accessibilityLabel("Show \(room.name) in launcher")
        }
    }
}
