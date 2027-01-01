import SwiftUI

@main
struct PrintPeekApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "cube.transparent").font(.system(size: 44)).foregroundStyle(.tint)
                Text("PrintPeek").font(.largeTitle.bold())
                Text("Preview your Bambu Studio projects in Finder.").font(.title3)
                Text("Select a .3mf, .gcode.3mf, .stl or .gcode file and press Space. Previews appear automatically when the extensions are enabled.")
                Divider()
                Label("Offline · Read-only · No printer connection", systemImage: "lock.shield")
                    .foregroundStyle(.secondary)
                Text("Development preview: embedded plate images and approximate interactive 3D models. Approximate read-only toolpath visualization.").font(.caption)
            }
            .padding(32).frame(width: 440, height: 300)
        }
        .windowResizability(.contentSize)
    }
}
