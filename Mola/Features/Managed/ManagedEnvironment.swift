import SwiftUI

private struct ManagedWorkspaceKey: EnvironmentKey {
    static let defaultValue: ManagedWorkspace? = nil
}

extension EnvironmentValues {
    var managedWorkspace: ManagedWorkspace? {
        get { self[ManagedWorkspaceKey.self] }
        set { self[ManagedWorkspaceKey.self] = newValue }
    }
}
