import CmdsCore
import SwiftUI

/// The Mac's saved passwords and login profiles (⋯ › Sign-ins), for Macs with `SyncFeature.signIns`. Passwords show as
/// sites and user names only and can be removed; a password itself never reaches the phone, so showing, copying,
/// adding and editing stay on the Mac (Settings › Browser › Saved Passwords…). Profiles show the panes using them; new
/// ones can be made and each workspace's profile for new browser panes chosen; renaming, removing and website data stay
/// on the Mac (Login Profiles…).
struct SignInsView: View {
    @Environment(CompanionClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var search = ""
    @State private var removing: SyncSavedPassword?
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Sign-ins")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            newName = ""
                            naming = true
                        } label: {
                            Label("New Login Profile", systemImage: "person.crop.circle.badge.plus")
                        }
                        .disabled(!canAct)
                        .accessibilityIdentifier("newLoginProfile")
                    }
                }
                .alert("New Login Profile", isPresented: $naming) {
                    TextField("Name", text: $newName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Cancel", role: .cancel) {}
                    Button("Create") { client.createLoginProfile(newName) }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                } message: {
                    Text("Browser panes in a profile keep their own sign-ins, apart from the other profiles.")
                }
                .alert("Couldn’t Change Sign-ins", isPresented: failureShown, presenting: client.signInFailure) { _ in
                    Button("OK") {}
                } message: { message in
                    Text(verbatim: message)
                }
        }
        // Asked again once connected (the sheet may open first) and after a reconnect, which drops what was shown.
        .task(id: client.status.isLive && client.macSharesSignIns) { client.requestSignIns() }
        // Sites and user names stay out of the app switcher's picture.
        .overlay {
            if scenePhase != .active {
                Rectangle().fill(.background).ignoresSafeArea()
                    .overlay { Image(systemName: "key").font(.largeTitle).foregroundStyle(.secondary) }
            }
        }
    }

    private var canAct: Bool { client.status.isLive && client.signIns != nil && client.pendingSignInAction == nil }

    private var failureShown: Binding<Bool> {
        Binding(get: { client.signInFailure != nil }, set: { if !$0 { client.signInFailure = nil } })
    }

    @ViewBuilder
    private var content: some View {
        if let signIns = client.signIns {
            List {
                passwords(signIns.passwords)
                if search.isEmpty {
                    profiles(signIns.profiles)
                    workspaces(signIns.workspaces, profiles: signIns.profiles.compactMap(\.name))
                }
            }
            .searchable(text: $search, prompt: Text("Search Saved Passwords"))
            .refreshable { client.requestSignIns() }
            .confirmationDialog(removalTitle, isPresented: removalShown, titleVisibility: .visible, presenting: removing) { entry in
                Button("Remove Password", role: .destructive) {
                    client.deleteSavedPassword(site: entry.site, username: entry.username)
                }
            } message: { _ in
                Text("It is removed from the Mac’s Keychain; the site will ask for it again.")
            }
        } else {
            ContentUnavailableView {
                Label(client.status.isLive ? String(localized: "Loading Sign-ins…") : client.status.label,
                      systemImage: "key")
            }
        }
    }

    // MARK: Saved passwords

    private func passwords(_ all: [SyncSavedPassword]) -> some View {
        let shown = SignInsText.filter(all, search)
        return Section {
            if shown.isEmpty {
                Text(all.isEmpty ? "No saved passwords." : "No matches.")
                    .foregroundStyle(.secondary)
            }
            ForEach(shown, id: \.self) { entry in
                PasswordRow(entry: entry)
                    .swipeActions {
                        Button("Remove", role: .destructive) { removing = entry }
                            .disabled(!canAct)
                    }
                    .contextMenu {
                        Button("Remove Password…", systemImage: "trash", role: .destructive) { removing = entry }
                            .disabled(!canAct)
                    }
            }
        } header: {
            Text("Saved Passwords")
        } footer: {
            Text("Passwords stay on the Mac: show, copy, add or edit them there in Settings › Browser › Saved Passwords.")
        }
    }

    private var removalShown: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var removalTitle: String {
        guard let removing else { return "" }
        return String(localized: "Remove the password of \(removing.username) for \(SignInsText.host(removing.site))?")
    }

    // MARK: Login profiles

    private func profiles(_ profiles: [SyncLoginProfile]) -> some View {
        Section {
            ForEach(profiles, id: \.name) { profile in
                VStack(alignment: .leading, spacing: 2) {
                    profile.name.map { Text(verbatim: $0) } ?? Text("Shared")
                    Text(SignInsText.usage(profile))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("profile-\(profile.name ?? "")")
            }
        } header: {
            Text("Login Profiles")
        } footer: {
            Text("Rename or remove profiles and clear their website data on the Mac in Settings › Browser › Login Profiles.")
        }
    }

    private func workspaces(_ workspaces: [SyncWorkspaceProfile], profiles: [String]) -> some View {
        Section {
            ForEach(workspaces, id: \.id) { workspace in
                Picker(selection: choice(of: workspace)) {
                    Text("Automatic").tag(SignInsChoice.automatic)
                    Text("Shared").tag(SignInsChoice.shared)
                    ForEach(profiles, id: \.self) { name in
                        Text(verbatim: name).tag(SignInsChoice.named(name))
                    }
                } label: {
                    // Its sidebar group under the name (#543), as the workspace list groups them.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: workspace.title)
                        if let group = workspace.group, !group.isEmpty {
                            Label { Text(verbatim: group) } icon: { Image(systemName: "folder") }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!canAct)
                .accessibilityIdentifier("workspaceProfile-\(workspace.id)")
            }
        } header: {
            Text("New Browser Panes")
        } footer: {
            Text("The profile a workspace’s new browser panes open in. Automatic: the one its browser panes already use, else its own. Panes already open keep theirs.")
        }
    }

    private func choice(of workspace: SyncWorkspaceProfile) -> Binding<SignInsChoice> {
        Binding(get: { SignInsChoice(workspace.choice) }, set: { new in
            guard new != SignInsChoice(workspace.choice) else { return }
            client.chooseLoginProfile(new.raw, forWorkspace: workspace.id)
        })
    }
}

private struct PasswordRow: View {
    let entry: SyncSavedPassword

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: SignInsText.host(entry.site))
                Text(verbatim: entry.username.isEmpty ? "—" : entry.username)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let date = entry.modifiedDate {
                Text(date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("password-\(entry.site)-\(entry.username)")
    }
}

/// A workspace's profile for new browser panes, as the picker shows it.
enum SignInsChoice: Hashable {
    case automatic, shared, named(String)

    init(_ raw: String?) {
        switch raw {
        case nil: self = .automatic
        case "": self = .shared
        case let name?: self = .named(name)
        }
    }

    /// As `signInAction` takes it: nil automatic, "" shared, else the name.
    var raw: String? {
        switch self {
        case .automatic: nil
        case .shared: ""
        case .named(let name): name
        }
    }
}

enum SignInsText {
    /// `example.com`, `localhost:3000` (`http://` kept for plain http, which only local sites may use).
    static func host(_ site: String) -> String {
        guard let url = URL(string: site), let host = url.host() else { return site }
        let port = url.port.map { ":\($0)" } ?? ""
        return (url.scheme == "http" ? "http://" : "") + host + port
    }

    static func filter(_ entries: [SyncSavedPassword], _ text: String) -> [SyncSavedPassword] {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return entries }
        return entries.filter { $0.site.localizedCaseInsensitiveContains(text) || $0.username.localizedCaseInsensitiveContains(text) }
    }

    static func usage(_ profile: SyncLoginProfile) -> String {
        var parts: [String] = []
        if profile.panes.isEmpty {
            parts.append(String(localized: "No panes"))
        } else {
            parts.append(profile.panes.joined(separator: ", "))
        }
        if profile.chosenBy > 0 {
            parts.append(String(AttributedString(localized: "Default of ^[\(profile.chosenBy) workspace](inflect: true)").characters))
        }
        return parts.joined(separator: " · ")
    }
}
