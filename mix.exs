defmodule WallyWest.MixProject do
  use Mix.Project

  def project do
    [
      app: :wally_west,
      version: "0.9.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      source_url: "https://github.com/eriktonon/wally-west",
      package: [
        licenses: ["Apache-2.0"],
        links: %{"GitHub" => "https://github.com/eriktonon/wally-west"}
      ],
      deps: deps(),
      elixirc_paths: ["lib"]
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :inets, :ssl, :xmerl],
      mod: {WallyWest.Application, []}
    ]
  end

  defp deps do
    [
      {:bandit, "~> 1.6"},
      {:plug, "~> 1.16"},
      {:jason, "~> 1.4"},
      {:telemetry, "~> 1.0"},
      {:sobelow, "~> 0.13", only: [:dev, :test], runtime: false}
    ]
  end
end
