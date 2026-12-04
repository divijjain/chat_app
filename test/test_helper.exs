# The load suite turns the cache on and spawns thousands of subscribers, so it is
# opt-in: `mix test --include load`.
ExUnit.start(exclude: [:load])
Ecto.Adapters.SQL.Sandbox.mode(ChatApp.Repo, :manual)
