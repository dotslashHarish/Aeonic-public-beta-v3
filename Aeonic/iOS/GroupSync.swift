#if os(iOS)
import SwiftUI

/// Keeps shared groups up to date while Aeonic is open, and knows whether that works.
@MainActor
final class GroupSync: ObservableObject {
    static let shared = GroupSync()
    @Published private(set) var error: String?          // why the last try didn't work
    @Published private(set) var checked: String?        // when it last worked, like 14:05
    private var watching = 0                            // group pages you're looking at
    private var next = Date.distantPast

    func done(_ problem: String?) {
        if error != problem { error = problem }
        if problem == nil {
            let t = Date().formatted(date: .omitted, time: .shortened)
            if checked != t { checked = t }
        }
        next = Date().addingTimeInterval(problem != nil ? 30 : watching > 0 ? 6 : 20)
    }

    /// Every few seconds on a group's page, every 20 elsewhere. A look with nothing new is a tiny request.
    func run(_ model: AppModel) async {
        while !Task.isCancelled {
            if Date() >= next {
                next = Date().addingTimeInterval(20)
                await model.syncGroups()
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// While a group page is open. Looks right away, then often.
    func watch() async {
        watching += 1; next = .distantPast
        defer { watching -= 1 }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
    }
}

/// Shown only when friends' changes can't come in: why, and a way to try again.
struct GroupSyncProblem: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var sync = GroupSync.shared
    @State private var trying = false
    var body: some View {
        if let e = sync.error {
            HStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark").font(.title3).foregroundStyle(Theme.amber)
                Text(e).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { trying = true; Task { await model.syncGroups(); trying = false } } label: {
                    Text("Try again").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent).opacity(trying ? 0 : 1).overlay { if trying { ProgressView() } }
                }
                .buttonStyle(.press).disabled(trying)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }
}
#endif
