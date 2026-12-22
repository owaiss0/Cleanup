@testable import Cleanup
import CleanupCore
import Foundation
import Testing

@MainActor
@Test func cancellingDraftLeavesRetainedEditorSafe() {
    let storage = FileManager.default.temporaryDirectory
        .appending(path: "CleanupWorkspaceTests-\(UUID().uuidString)")
    let workspace = Workspace(store: JobStore(directory: storage))
    let original = Job(kind: .cleanup)
    workspace.select(original)
    let closedEditor = workspace.draftBinding(for: original)
    closedEditor.cleanup.minimumAgeDays.wrappedValue = 30
    #expect(workspace.draft?.cleanup.minimumAgeDays == 30)

    workspace.cancelEdits()
    #expect(workspace.draft == nil)
    #expect(workspace.isQuickScan)
    #expect(closedEditor.cleanup.minimumAgeDays.wrappedValue == original.cleanup.minimumAgeDays)
    closedEditor.name.wrappedValue = "Edit from closed editor"
    #expect(workspace.draft == nil)

    workspace.select(original)
    let reopenedEditor = workspace.draftBinding(for: original)
    reopenedEditor.name.wrappedValue = "Current draft"
    closedEditor.name.wrappedValue = "Late edit from closed editor"
    #expect(workspace.draft?.name == "Current draft")
}
