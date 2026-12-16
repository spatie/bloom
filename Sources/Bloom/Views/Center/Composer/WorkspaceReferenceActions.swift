import SwiftUI
import AppKit
import BloomCore

/// What the chip and the popover row both do with a reference, said once.
@MainActor
enum WorkspaceReferenceActions {
    static func open(_ reference: WorkspaceReference, in model: WorkspaceModel, externally: Bool) {
        guard let address = reference.url, let url = URL(string: address), LinkPolicy.opens(url) else { return }
        if externally {
            NSWorkspace.shared.open(url)
        } else {
            BrowserTab.open(url, in: model)
        }
    }

    static func removalLine(_ removal: WorkspaceReference.Removal) -> String {
        let who = removal.by == .agent ? "the agent" : "you"
        return "Removed by \(who) \(removal.at.formatted(.relative(presentation: .named)))"
    }

    @ViewBuilder
    static func menu(
        for reference: WorkspaceReference, model: WorkspaceModel, list: WorkspaceReferenceList
    ) -> some View {
        if reference.url != nil {
            Button("Open in Browser Tab") { open(reference, in: model, externally: false) }
            Button("Open in Default Browser") { open(reference, in: model, externally: true) }
            Button("Copy Address") { Clipboard.copy(reference.url ?? "") }
        }
        if !reference.detail.isEmpty {
            Button("Copy Detail") { Clipboard.copy(reference.detail) }
        }
        Divider()
        Button("Remove", role: .destructive) {
            Task { await list.remove(reference.id, store: model.store) }
        }
    }
}

/// The SF Symbol each kind is drawn with.
enum WorkspaceReferenceSymbol {
    static func name(for reference: WorkspaceReference) -> String {
        // A link icon on something with no address promises a click that goes nowhere.
        if reference.kind == .other, reference.url == nil { return "note.text" }
        return name(for: reference.kind)
    }

    static func name(for kind: WorkspaceReference.Kind) -> String {
        switch kind {
        case .task: "checklist"
        case .mergeRequest: "arrow.triangle.pull"
        case .environment: "globe"
        case .doc: "doc.text"
        case .credential: "key"
        case .other: "link"
        }
    }
}
