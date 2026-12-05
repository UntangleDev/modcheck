defmodule Modcheck.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/untangledev/modcheck"

  def project do
    [
      app: :modcheck,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      dialyzer: dialyzer(),
      test_coverage: [
        ignore_modules: [Mix.Tasks.Modcheck.Update],
        summary: [threshold: 95]
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.1", only: [:dev, :test]},
      {:benchee, "~> 1.3", only: :dev}
    ]
  end

  defp description do
    """
    Production-grade UK bank account modulus checking implementing the official
    Vocalink (Pay.UK) specification (v9.20), including all 14 exceptions,
    nonstandard account normalisation, and lock-free persistent_term lookups.
    """
  end

  defp package do
    [
      name: "modcheck",
      licenses: ["MIT"],
      files: ~w(lib priv/vocalink .formatter.exs mix.exs README.md LICENSE),
      links: %{
        "GitHub" => @source_url,
        "Vocalink Specification" => "https://www.vocalink.com/tools/modulus-checking/"
      }
    ]
  end

  defp docs do
    [
      main: "Modcheck",
      source_ref: "v#{@version}",
      source_url: @source_url,
      extras: ["README.md", "LICENSE"],
      groups_for_modules: [
        "Core API": [
          Modcheck,
          Modcheck.Result,
          Modcheck.CheckDetail,
          Modcheck.Error
        ],
        "Normalisation & Engine": [
          Modcheck.Normaliser,
          Modcheck.Engine
        ],
        "Vocalink Tables": [
          Modcheck.Table,
          Modcheck.Parser,
          Modcheck.WeightRule
        ],
        "Mix Tasks": [
          Mix.Tasks.Modcheck.Update
        ]
      ]
    ]
  end

  defp dialyzer do
    [
      plt_add_apps: [:mix],
      plt_file: {:no_warn, "priv/plts/project.plt"}
    ]
  end
end
