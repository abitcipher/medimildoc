defmodule AppWeb.Brand do
  @moduledoc """
  The product's name and logo on this installation: `BRAND_NAME`, and
  `BRAND_LOGO_FILE`, a PNG or SVG file readable by the server
  (`config/runtime.exs`). Unset: "HR Admin" and no picture.

  The logo is served at `/brand/logo` (`AppWeb.BrandController`); its
  address carries the file's digest, so browsers keep it until it changes.
  """

  @default "HR Admin"

  @spec name() :: String.t()
  def name, do: config()[:name] || @default

  @doc "The logo's address, or nil without one."
  @spec logo_path() :: String.t() | nil
  def logo_path do
    case logo() do
      %{digest: digest} -> "/brand/logo?v=" <> digest
      nil -> nil
    end
  end

  @doc "The logo's content, type and digest; read once per file."
  @spec logo() :: %{body: binary(), type: String.t(), digest: String.t()} | nil
  def logo do
    file = config()[:logo_file]

    case :persistent_term.get(__MODULE__, nil) do
      {^file, logo} ->
        logo

      _ ->
        logo = read(file)
        :persistent_term.put(__MODULE__, {file, logo})
        logo
    end
  end

  defp read(file) when is_binary(file) do
    type = %{".png" => "image/png", ".svg" => "image/svg+xml"}[Path.extname(file)]

    with true <- is_binary(type), {:ok, body} <- File.read(file) do
      digest = :sha256 |> :crypto.hash(body) |> Base.encode16(case: :lower) |> binary_part(0, 12)
      %{body: body, type: type, digest: digest}
    else
      _ -> nil
    end
  end

  defp read(_file), do: nil

  defp config, do: Application.get_env(:app, __MODULE__, [])
end
