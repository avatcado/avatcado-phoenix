defmodule Avatcado.Phoenix.Provider do
  @moduledoc false

  @type t :: {module(), atom(), [term()]} | (Plug.Conn.t() -> term())

  def unique_options?(opts) do
    Keyword.keyword?(opts) and length(opts) == length(Enum.uniq(Keyword.keys(opts)))
  end

  def options!(opts, keys) do
    unless unique_options?(opts) and Enum.all?(Keyword.keys(opts), &(&1 in keys)) do
      raise ArgumentError, "Invalid Avatcado settings"
    end

    opts
  end

  def validate!({module, function, args} = provider)
      when is_atom(module) and is_atom(function) and is_list(args), do: provider

  def validate!(provider) when is_function(provider, 1), do: provider
  def validate!(_), do: raise(ArgumentError, "Expected a request provider function or MFA tuple")

  def resolve(provider, conn) do
    case provider do
      {module, function, args} -> apply(module, function, [conn | args])
      fun -> fun.(conn)
    end
  catch
    _, _ -> :error
  end
end
