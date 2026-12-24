#if os(iOS)
import SwiftUI

private struct Done: Codable { let id: String }
private struct Link: Codable { let link: String }

/// On a group's page: invite friends, or see who has it on their phone.
struct InviteRow: View {
    @ObservedObject private var sync = GroupSync.shared
    let group: GroupInfo
    let action: () -> Void
    private func list(_ n: [String]) -> String { n.count > 3 ? "\(n.count) friends" : n.formatted(.list(type: .and).locale(Locale(identifier: "en"))) }
    var body: some View {
        let on = group.members.filter { $0.id != group.me && $0.joined && !$0.gone }.map(\.name), off = group.waiting
        let missing = group.onlyHere || !off.isEmpty && group.link != nil       // someone in it can't see it
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: group.link == nil ? "paperplane.fill" : "iphone").font(.subheadline.weight(.semibold)).foregroundStyle(missing ? Theme.amber : Theme.accent)
                    .frame(width: 36, height: 36).background((missing ? Theme.amber : Theme.accent).opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.onlyHere ? "\(list(off)) can't see this yet" : group.link == nil ? "Invite friends" : on.isEmpty ? "Nobody has joined yet" : "Shared with \(list(on))").font(.body.weight(.medium))
                    Text(group.onlyHere ? "Send the link, then it's on their phone too." : group.link == nil ? "What they add shows up here by itself." : on.isEmpty ? "Send the link again" : missing ? "\(list(off)) \(off.count == 1 ? "hasn't" : "haven't") joined yet. Send the link again" : sync.checked.map { "Everyone sees the same bills. Checked \($0)" } ?? "Everyone sees the same bills.").font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
        .buttonStyle(.press)
    }
}

/// The link for a group: make it, send it, see who joined, turn it off.
struct InviteSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: GroupInfo
    var split: String? = nil                    // opened right after you split this
    @AppStorage("groupName") private var saved = ""
    @State private var name = ""
    @State private var made: String?
    @State private var error: String?
    @State private var working = false
    @State private var asking = false
    @State private var copied = false
    private var noName: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            AppForm {
                if let link = (made ?? group.link).flatMap(URL.init) {
                    Section {
                        ShareLink(item: link, subject: Text(group.name), message: Text("Join \(group.name) and add what you paid:")) { Label("Send the link", systemImage: "paperplane.fill").fontWeight(.semibold) }
                        Button { UIPasteboard.general.url = link; copied = true } label: { Label(copied ? "Copied" : "Copy the link", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    } footer: { Text("Your friend taps it, opens it in Aeonic and chooses their name. Without Aeonic it works in their browser. Whoever has the link can see and add bills, so only send it to people in \(group.name).") }
                    if !group.alone { Section("Who's in") {
                        ForEach(group.members.filter { !$0.gone && $0.id != group.me }) { m in
                            HStack(spacing: 12) {
                                GroupBadge(name: m.name, size: 32, round: true)
                                Text(m.name)
                                Spacer()
                                Text(m.joined ? "Joined" : "Not yet").foregroundStyle(m.joined ? Theme.accent : Color.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } }
                    Section { Button("Turn off the link", role: .destructive) { asking = true }.disabled(working) } footer: { if let error { Text(error).foregroundStyle(Theme.bad) } }
                } else {
                    if let split {
                        Section { Label("\(split) is split. \(group.waiting.count == 1 ? group.waiting[0] : "Your friends") can't see it until you send the link.", systemImage: "eye.slash").foregroundStyle(Color.primary) }
                    }
                    Section {
                        TextField("What friends call you", text: $name).textContentType(.givenName).submitLabel(.done).dictates($name)
                    } header: { Text("Your name") } footer: {
                        if let error { Text(error).foregroundStyle(Theme.bad) }
                        else { Text("Friends see this name, the bills in \(group.name) and who owes what. They never see your bank, your balance or anything else in Aeonic. The bills are locked on your iPhone before they're sent; only the link opens them.") }
                    }
                    Section {
                        Button { make() } label: {
                            Text("Make the link").fontWeight(.semibold).opacity(working ? 0 : 1).foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(Theme.accent, in: Capsule()).overlay { if working { ProgressView().tint(Theme.onAccent) } }
                        }
                        .buttonStyle(.press).disabled(noName || working).opacity(noName ? 0.4 : 1)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                }
            }
            .navigationTitle("Invite to \(group.name)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if made == nil && group.link == nil { ToolbarItem(placement: .cancellationAction) { Button(split == nil ? "Cancel" : "Not now") { dismiss() } } }
                else { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .confirmationDialog("Turn off the link?", isPresented: $asking, titleVisibility: .visible) {
                Button("Turn off", role: .destructive) { off() }
            } message: { Text("Your friends lose the group unless they have Aeonic, and nothing updates any more. You keep everything.") }
        }
        .onAppear { if name.isEmpty { name = group.myName == "You" ? saved : group.myName } }
    }

    private func make() {
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                let l: Link = try await model.api.send("POST", "api/groups/\(group.id)", body: ["action": "share", "name": name])
                saved = name
                withAnimation(Motion.spring) { made = l.link }
                await model.refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
    private func off() {
        working = true
        Task {
            defer { working = false }
            do {
                let _: OK = try await model.api.send("POST", "api/groups/\(group.id)", body: ["action": "unshare"])
                model.message = "The link is off"
                await model.refresh()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// A friend's link: which one are you?
struct JoinSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var link: String
    var onDone: (String) -> Void
    @AppStorage("groupName") private var saved = ""
    @State private var invite: GroupInvite?
    @State private var me: String?
    @State private var name = ""
    @State private var error: String?
    @State private var working = false
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            AppForm {
                if let i = invite {
                    Section {
                        ForEach(i.people.filter { !$0.joined } + i.people.filter(\.joined)) { p in
                            Button { me = p.id; typing = false } label: { row(p.name, p.joined ? "Joined already" : nil, on: me == p.id) }
                        }
                        Button { me = ""; typing = true } label: { row("Someone else", nil, on: me == "", other: true) }
                        if me == "" { TextField("Your name", text: $name).textContentType(.givenName).focused($typing).dictates($name) }
                    } header: { Text("Which one are you?") } footer: { note("Your part of each bill counts as your spending. Friends never see your bank or your balance.") }
                } else {
                    Section {
                        TextField("Paste the link", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go).onSubmit { look() }
                        PasteButton(payloadType: String.self) { s in Task { @MainActor in link = s.first ?? ""; look() } }.labelStyle(.titleAndIcon)
                    } footer: { note("A friend with Aeonic sends it from their group.") }
                }
            }
            .overlay { if working && invite == nil { ProgressView().controlSize(.large) } }
            .navigationTitle(invite.map { "Join \($0.name)" } ?? "Join a group").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if invite == nil { Button("Next") { look() }.disabled(link.isEmpty || working) }
                    else { Button("Join") { join() }.disabled(me == nil || (me == "" && name.trimmingCharacters(in: .whitespaces).isEmpty) || working) }
                }
            }
        }
        .onAppear { name = saved; if !link.isEmpty { look() } }
    }

    @ViewBuilder private func note(_ s: String) -> some View { if let error { Text(error).foregroundStyle(Theme.bad) } else { Text(s) } }

    private func row(_ name: String, _ note: String?, on: Bool, other: Bool = false) -> some View {
        HStack(spacing: 12) {
            if other { Image(systemName: "plus").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent).frame(width: 32, height: 32).background(Theme.accent.opacity(0.16), in: Circle()) }
            else { GroupBadge(name: name, size: 32, round: true) }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).foregroundStyle(Color.primary)
                if let note { Text(note).font(.caption).foregroundStyle(Color.secondary) }
            }
            Spacer()
            if on { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Theme.accent) }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func look() {
        guard !working else { return }
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                let i: GroupInvite = try await model.api.send("POST", "api/groups/look", body: ["link": link])
                if let id = i.group { dismiss(); onDone(id); return }       // you're in it already
                withAnimation(Motion.spring) { invite = i; me = i.me ?? (i.people.allSatisfy(\.joined) ? "" : nil) }     // the same person as last time, or new when no name is free
            } catch { self.error = error.localizedDescription }
        }
    }
    private func join() {
        working = true; error = nil
        Task {
            defer { working = false }
            do {
                var body: [String: Any] = ["link": link]
                if let me, !me.isEmpty { body["member"] = me; saved = invite?.people.first { $0.id == me }?.name ?? saved } else { body["name"] = name; saved = name }
                let d: Done = try await model.api.send("POST", "api/groups/join", body: body)
                model.message = "You're in \(invite?.name ?? "the group")"
                await model.refresh()
                dismiss()
                onDone(d.id)
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
