defmodule QPBX.Web.Logo do
  @moduledoc """
  The Q-PBX logo, drawn inline so it takes the theme's colour (`.qpbx-logo` in app.css: dark
  teal on light, light teal on dark). The shapes are read from `priv/static/images/logo.svg`
  when this module compiles, so that file stays the single source.
  """
  use Phoenix.Component

  @source Path.expand("../../../../priv/static/images/logo.svg", __DIR__)
  @external_resource @source
  @svg File.read!(@source)
  @mark for [_, t, d] <- Regex.scan(~r/<path transform="([^"]+)" d="([^"]+)"\/>/, @svg),
            do: %{t: t, d: d}
  # The name: one stroked path (the mark's paths are filled).
  @text Regex.run(~r/<path fill="none"[^>]* d="([^"]+)"\/>/, @svg) |> List.last()
  3 = length(@mark)

  attr :class, :string, default: "h-8"
  attr :mark_only, :boolean, default: false, doc: "the hexagon without the name"

  attr :brand, :map, default: nil, doc: "its logos (`QPBX.Core.brand/1`) instead of ours"

  def logo(%{brand: %{light: %{}}} = assigns) do
    ~H"""
    <img
      :for={{logo, theme} <- [{@brand.light, "brand-light"}, {@brand.dark, "brand-dark"}]}
      src={path(logo)}
      alt={@brand.name}
      class={[
        "object-contain",
        theme,
        if(@mark_only, do: "max-w-40 max-h-24", else: [@class, "max-w-48"])
      ]}
    />
    """
  end

  # A brand with a name and no logo: its name, never our logo beside it.
  def logo(%{brand: %{own?: true}} = assigns) do
    ~H"""
    <span
      dir="auto"
      class={[
        "qpbx-logo font-semibold",
        if(@mark_only,
          do: "max-w-40 text-center text-2xl break-words",
          else: [@class, "flex max-w-48 items-center text-xl leading-6"]
        )
      ]}
    >
      <span class={!@mark_only && "truncate"}>{@brand.name}</span>
    </span>
    """
  end

  def logo(assigns) do
    assigns = assign(assigns, mark: @mark, text: @text)

    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      viewBox={if @mark_only, do: "0 0 231 268", else: "0 0 991.0943 268"}
      class={["qpbx-logo", @class]}
      role="img"
      aria-label="Q-PBX"
    >
      <g transform="translate(-24,-16)">
        <g fill="currentColor" transform="matrix(9.095633,0,0,9.095633,-165.62474,-132.43363)">
          <path :for={p <- @mark} transform={p.t} d={p.d} />
        </g>
        <path
          :if={!@mark_only}
          fill="none"
          stroke="currentColor"
          stroke-width="19"
          stroke-linejoin="round"
          transform="translate(0,-11.278447)"
          d={@text}
        />
      </g>
    </svg>
    """
  end

  @doc "Where a brand's logo is served; its key in the address, so a new one is fetched at once."
  def path(%{owner: id, theme: theme, key: key}),
    do: "/brand/#{id}/#{theme}?v=#{:erlang.phash2(key)}"

  @qfiber_source Path.expand("../../../../priv/static/images/qfiber.svg", __DIR__)
  @external_resource @qfiber_source
  @qfiber for [_, t, d] <-
                Regex.scan(
                  ~r/<path transform="([^"]+)" d="([^"]+)"\/>/,
                  File.read!(@qfiber_source)
                ),
              do: %{t: t, d: d}
  9 = length(@qfiber)

  attr :class, :string, default: "h-4"

  @doc "The qFiber logo (the maker's credit), inline in the theme's logo colour."
  def qfiber(assigns) do
    assigns = assign(assigns, paths: @qfiber)

    ~H"""
    <svg
      xmlns="http://www.w3.org/2000/svg"
      viewBox="0 0 800 223.50984"
      class={["qpbx-logo", @class]}
      role="img"
      aria-label="qFiber"
    >
      <g fill="currentColor" transform="translate(219.075,-26.458333)">
        <g transform="matrix(7.7548499,0,0,7.7548499,-382.4277,-102.58696)">
          <path :for={p <- @paths} transform={p.t} d={p.d} />
        </g>
      </g>
    </svg>
    """
  end
end
