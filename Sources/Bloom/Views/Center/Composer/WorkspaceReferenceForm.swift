import SwiftUI
import BloomCore

/// What the form holds while it is open. `kind` nil is "work it out from the address".
struct WorkspaceReferenceDraft: Equatable {
    var id: WorkspaceReferenceID?
    var kind: WorkspaceReference.Kind?
    var title = ""
    var url = ""
    var detail = ""

    init() {}

    init(_ reference: WorkspaceReference) {
        id = reference.id
        kind = reference.kind
        title = reference.title
        url = reference.url ?? ""
        detail = reference.detail
    }

    /// Every field named, so an edit can clear an address or a detail.
    var change: WorkspaceReference.Change {
        WorkspaceReference.Change(kind: kind, title: title, url: url, detail: detail)
    }
}

struct WorkspaceReferenceForm: View {
    let model: WorkspaceModel
    let list: WorkspaceReferenceList
    let onSaved: () -> Void
    let onCancel: () -> Void

    @State private var draft: WorkspaceReferenceDraft

    @State private var problem: String?
    @State private var isSaving = false

    init(
        draft: WorkspaceReferenceDraft, model: WorkspaceModel, list: WorkspaceReferenceList,
        onSaved: @escaping () -> Void, onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: draft)
        self.model = model
        self.list = list
        self.onSaved = onSaved
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            Text(draft.id == nil ? "Add Reference" : "Edit Reference").font(Typo.captionEmphasis)
            Form {
                Picker("Kind", selection: $draft.kind) {
                    if draft.id == nil {
                        Text("Automatic").tag(WorkspaceReference.Kind?.none)
                    }
                    ForEach(WorkspaceReference.Kind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(WorkspaceReference.Kind?.some(kind))
                    }
                }
                TextField("Title", text: $draft.title, prompt: Text("Task: export invoices"))
                TextField("Address", text: $draft.url, prompt: Text("https://"))
                TextField("Detail", text: $draft.detail, prompt: Text("Login: name@example.com"))
            }
            .formStyle(.columns)
            // Return in any field saves; the default button alone did not catch it in a popover.
            .onSubmit(save)
            if let problem {
                Text(problem).font(Typo.micro).foregroundStyle(Palette.warning)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        let checked: WorkspaceReference.Change
        do throws(WorkspaceReference.Problem) {
            checked = try draft.change.validated()
        } catch {
            problem = error.reason
            return
        }
        isSaving = true
        Task {
            let failure: String? = if let id = draft.id {
                await list.edit(id, checked, store: model.store)
            } else {
                await list.add(checked, store: model.store)
            }
            isSaving = false
            if let failure {
                problem = failure
            } else {
                onSaved()
            }
        }
    }
}
