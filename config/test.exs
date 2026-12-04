import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :chat_app, ChatApp.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "chat_app_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# No cooldown, so every message is a leading edge and goes out on its own. The
# batching itself is covered by `ChatApp.Chat.FanoutTest`, which starts its own
# instances with an explicit window.
#
# `idle_ms: :infinity` keeps a room alive for the length of a test: an idle stop
# mid-test would drop the room out from under an assertion.
config :chat_app, ChatApp.Chat.Fanout, window_ms: 0, idle_ms: :infinity

# The supervised Fanout runs outside every test's Sandbox ownership, so warming
# from Postgres there would raise. Off also means one global ETS table cannot
# leak messages between async tests: reads go to Postgres, as they did before.
config :chat_app, ChatApp.Chat.Cache, enabled: false

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :chat_app, ChatAppWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "1M4q8MSXxWCqmLN4p/3kUdlBP3VChavwX0m//inh/s8tRKcrc11midUsWqnQYCFf",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
