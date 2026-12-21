import SwiftUI

extension View {
    /// Cuts a long modifier chain's type short. SwiftUI nests every modifier one level deeper in a
    /// view's type; dozens of them made the Swift runtime's type decoding overflow the iPhone's 1 MB
    /// main-thread stack when a reader page was pushed (it only happened on a real phone -- the
    /// simulator's stack is bigger). The reader pages put one of these every dozen or so modifiers.
    func typeErased() -> AnyView { AnyView(self) }
}
