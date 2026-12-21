config = Config.Reader.read!("config/runtime.exs", env: :prod)

%Avatcado.Client{timeout: 3000, total_timeout: 6000, retries: 1} =
  config[:checkout][:avatcado_client]

"synthetic-webhook-key-v1" = config[:checkout][:webhook_secret]
IO.puts("Runtime configuration verified")
