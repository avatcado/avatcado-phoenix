import Config

if config_env() == :prod do
  secret = System.fetch_env!("AVATCADO_WEBHOOK_SECRET")
  if String.trim(secret) == "", do: raise("Missing webhook secret")

  config :checkout,
    avatcado_client:
      Avatcado.new!(
        api_key: System.fetch_env!("AVATCADO_API_KEY"),
        timeout: 3000,
        total_timeout: 6000,
        retries: 1
      ),
    webhook_secret: secret
end
