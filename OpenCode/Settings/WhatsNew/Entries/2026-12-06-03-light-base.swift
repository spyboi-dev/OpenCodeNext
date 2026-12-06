nonisolated extension WhatsNewShipped {
  static let lightBase: WhatsNewEntry = .feature(
    id: "light-base",
    day: "2026-12-06",
    title: "Smaller Download, More Memory",
    symbol: "arrow.down.circle",
    tint: .blue,
    summary: "Setup now downloads a 148 MB system image instead of 475 MB, and the engine gets the memory your device can give it instead of a fixed 1 GB.",
    details: [
      "On first start the app installs its tools (OpenCode, Node, git and friends) once, with progress on the startup screen; later starts work offline.",
      "The agent can install a browser by itself when a task needs one — ask it to open a page and take a screenshot.",
      "Updates name their download size before you tap Update. Your sessions, settings and projects carry over.",
      "The startup background now visibly drifts, and a dropped connection recovers without leaving the status stuck on Reconnecting.",
    ],
    example: "Ask the agent to open example.com in a browser and screenshot it"
  )
}
