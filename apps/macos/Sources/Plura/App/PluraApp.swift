import PluraCore
import SwiftUI

@main
struct PluraApp: App {
    var body: some Scene {
        WindowGroup {
            Text(verbatim: "Plura \(coreVersion())")
                .frame(minWidth: 480, minHeight: 320)
        }
    }
}
