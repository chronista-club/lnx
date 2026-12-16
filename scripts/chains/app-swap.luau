-- R-Peek Chains: 作業ツリーの Release build で ~/Applications/LnxCreare.app と常駐 lnx-server を差し替える（design 98）。
--
-- detached = true: worker を呼び出し元から切り離す（launchd job として走り、差し替え中も中断しない）。
-- 4 段はそれぞれ `mise run app:swap -- --phase <id>`。
return function(ctx)
  local function phase(id, label)
    return { id = id, label = label, cmd = { "mise", "run", "app:swap", "--", "--phase", id } }
  end
  return {
    id = "app:swap:detached",
    label = "App Swap",
    description = "作業ツリーの Release build で ~/Applications/LnxCreare.app と常駐 lnx-server を差し替えて再起動",
    slot = "app-swap",
    detached = true,
    phases = {
      phase("preflight", "Preflight"),
      phase("build", "Build & Sign"),
      phase("swap", "Stop & Swap"),
      phase("launch", "Launch & Ready"),
    },
  }
end
