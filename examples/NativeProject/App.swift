import SwiftUI

@main struct NativeTestApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 16) {
                Image(systemName: "hammer.fill").font(.largeTitle)
                Text("Built on device").font(.title2)
                Text("iOS 27.3 native compiler smoke test")
            }.padding()
        }
    }
}
