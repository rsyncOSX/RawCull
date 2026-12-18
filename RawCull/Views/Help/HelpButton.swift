import SwiftUI

/// The round question-mark button that opens Help at the topic of the controls beside it.
struct HelpButton: View {
    let topic: HelpTopic
    @Environment(\.openWindow) private var openWindow
    @Environment(HelpNavigation.self) private var navigation: HelpNavigation?

    var body: some View {
        if let navigation {
            HelpLink {
                navigation.choose(topic)
                openWindow(id: HelpNavigation.windowID)
            }
            .controlSize(.small)
            .help("Help: \(topic.title)")
            .accessibilityLabel("Help: \(topic.title)")
        }
    }
}
