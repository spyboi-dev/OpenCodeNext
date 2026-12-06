import SwiftUI

/// Localhost ports: services listening on these ports inside
/// OpenCode's system are reachable at the same 127.0.0.1 address
/// on this iPhone (Safari, other apps, tools).
struct LocalhostSettingsView: View {
  @EnvironmentObject private var engine: EngineHost
  @State private var newPort = ""
  @State private var listening: [Int] = []

  var body: some View {
    List {
      Section {
        LabeledContent("Status", value: engine.localhostProxyRunning ? "Running" : "Stopped")
      } footer: {
        Text("Running in Background keeps these ports reachable while OpenCode is in the background.")
      }
      Section {
        ForEach(engine.localhostPorts, id: \.self) { port in
          Text("127.0.0.1:\(String(port))").monospacedDigit()
        }
        .onDelete { offsets in
          var ports = engine.localhostPorts
          ports.remove(atOffsets: offsets)
          engine.setLocalhostPorts(ports)
        }
        HStack {
          TextField("Port", text: $newPort)
            .keyboardType(.numberPad)
            .monospacedDigit()
          Button("Add") { addPort() }
            .disabled(Int(newPort) == nil)
        }
      } header: {
        Text("Ports")
      } footer: {
        Text("These ports are always forwarded while OpenCode is running. Ports 4096 and 8000 are already connected.")
      }
      Section {
        if listening.isEmpty {
          Text("Nothing listening right now").foregroundStyle(.secondary)
        } else {
          ForEach(listening, id: \.self) { port in
            Text("127.0.0.1:\(String(port))").monospacedDigit()
          }
        }
      } header: {
        Text("Listening now")
      } footer: {
        Text("Found automatically. Start a server inside OpenCode and it appears here within a second.")
      }
    }
    .navigationTitle("Localhost")
    .navigationBarTitleDisplayMode(.inline)
    .task {
      while !Task.isCancelled {
        listening = engine.localhostListeningPorts
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private func addPort() {
    guard let port = Int(newPort), (1...65535).contains(port) else { return }
    var ports = engine.localhostPorts
    if !ports.contains(port) {
      ports.append(port)
      engine.setLocalhostPorts(ports.sorted())
    }
    newPort = ""
  }
}
