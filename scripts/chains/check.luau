-- R-Peek Chains: Lnx ワークスペース検査（Rust clippy & test → Swift SDK test → Mac App test）。
return {
  id = "check",
  label = "Check & Test",
  description = "cargo clippy & test → swift test (clients/swift) → mise run mac:test",
  slot = "lnx-build",
  phases = {
    {
      id = "clippy",
      label = "Rust Clippy",
      cmd = { "cargo", "clippy", "--workspace", "--all-targets", "--", "-D", "warnings" },
    },
    {
      id = "rust-test",
      label = "Rust Tests",
      cmd = { "cargo", "test", "--workspace" },
    },
    {
      id = "swift-sdk",
      label = "Swift Client Tests",
      cmd = { "swift", "test", "--package-path", "clients/swift" },
    },
    {
      id = "mac-test",
      label = "Mac App Tests",
      cmd = { "mise", "run", "mac:test" },
    },
  },
}
