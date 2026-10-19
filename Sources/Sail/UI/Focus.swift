import SwiftUI

extension View {
    /// Puts keyboard focus in this field when it appears. Retries briefly, because a page being
    /// shown at the same moment (or the window becoming key) can otherwise win the race.
    func focusOnAppear(_ focused: FocusState<Bool>.Binding) -> some View {
        onAppear {
            focused.wrappedValue = true
            Task { @MainActor in
                for delay in [50, 150, 300] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    if !focused.wrappedValue { focused.wrappedValue = true }
                }
            }
        }
    }
}
