defmodule AppWeb.BrandController do
  @moduledoc "This installation's logo (`AppWeb.Brand`), for everybody: the sign-in page shows it."
  use AppWeb, :controller

  def logo(conn, _params) do
    case AppWeb.Brand.logo() do
      nil ->
        send_resp(conn, 404, "")

      %{body: body, type: type} ->
        conn
        |> put_resp_content_type(type, nil)
        |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
        # An SVG opened by its address runs nothing.
        |> put_resp_header(
          "content-security-policy",
          "default-src 'none'; style-src 'unsafe-inline'"
        )
        |> send_resp(200, body)
    end
  end
end
