import SwiftUI

// The current app with the overview fixture's stores, as a reference for the proposals.
let designScenarios: [DesignScenario] = [
    DesignScenario(name: "baseline-current-app") { context in
        AnyView(TrackerWindow(runtime: context.runtime))
    }
]
