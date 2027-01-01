import ArtCore
import SwiftUI

/// Asks about shapes that changed both here and in Blender. Keeping both is always offered,
/// and is what happens unless someone chooses otherwise.
struct MergeSheet: View {
    let studio: Studio
    @State private var plan: MergePlan
    private let title: String

    init(studio: Studio, merging: Studio.Merging) {
        self.studio = studio
        _plan = State(initialValue: merging.plan)
        title = merging.title
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($plan.conflicts) { $conflict in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(conflict.name).font(.headline)
                            Text(explain(conflict)).font(.subheadline).foregroundStyle(.secondary)
                            Picker("Keep", selection: $conflict.keep) {
                                Text(conflict.isGoneOnPhone ? "Leave it out" : conflict.isGoneInBlender ? "Keep it" : "Only this one").tag(MergePlan.Keep.phone)
                                Text(conflict.isGoneInBlender ? "Delete it" : conflict.isGoneOnPhone ? "Bring it back" : "Only Blender's").tag(MergePlan.Keep.blender)
                                if !conflict.isGoneOnPhone, !conflict.isGoneInBlender {
                                    Text("Keep both").tag(MergePlan.Keep.both)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.vertical, 6)
                    }
                } header: {
                    Text("Changed in both places")
                } footer: {
                    Text("If you keep only one, the other is replaced. Undo takes all of it back in one step.")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not now") { studio.merging = nil } }
                ToolbarItem(placement: .confirmationAction) { Button("Bring in") { studio.finishMerge(plan) } }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.orange)
    }

    private func explain(_ conflict: MergePlan.Conflict) -> String {
        if conflict.isGoneOnPhone { return "You deleted this here, and it was changed in Blender." }
        if conflict.isGoneInBlender { return "This was deleted in Blender, and you changed it here." }
        return "You changed this here, and it was changed in Blender too."
    }
}
