import Config

# Public synthetic key for the in-process demo only.
if config_env() in [:dev, :test],
  do: config(:checkout, webhook_secret: "synthetic-webhook-key-v1")

config :checkout, Checkout.Endpoint,
  server: false,
  adapter: Bandit.PhoenixAdapter,
  url: [host: "localhost"],
  render_errors: [formats: [json: Checkout.ErrorJSON], layout: false]

config :phoenix, :json_library, Jason
config :phoenix, :filter_parameters, ["password", "token", "number", "secret"]
config :logger, level: :warning
