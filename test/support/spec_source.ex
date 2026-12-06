defmodule AshAcceptance.Test.SpecSource do
  @moduledoc """
  Compiles spec modules from source in tests, so a test can declare a variant and
  find the line each declaration is on.
  """

  @doc "The source of a spec module named `module` holding `body`; `opts` override its hosts."
  @spec module(module(), String.t(), keyword()) :: String.t()
  def module(module, body, opts \\ []) do
    personas = Keyword.get(opts, :personas, "AshAcceptance.Test.Personas")
    world = Keyword.get(opts, :world, "AshAcceptance.Test.World")
    gettext = Keyword.get(opts, :gettext, "AshAcceptance.Test.Gettext")
    gettext = if gettext, do: ",\n    gettext: #{gettext}", else: ""
    surfaces = Keyword.get(opts, :surfaces, "surfaces: AshAcceptance.Test.Surfaces")

    """
    defmodule #{inspect(module)} do
      use AshAcceptance.Spec,
        #{surfaces},
        personas: #{personas},
        world: #{world}#{gettext}

      item "OFF-1" do
        locales [:en]
      end

    #{body}
    end
    """
  end

  @doc """
  One criterion `:sample` with `lines` as its body after the default header
  (`id "OFF-1/AC-1"`, a risk and a wording). `header: false` leaves the header out.
  """
  @spec criterion(String.t(), keyword()) :: String.t()
  def criterion(lines, opts \\ []) do
    name = Keyword.get(opts, :name, "sample")
    id = Keyword.get(opts, :id, "OFF-1/AC-1")

    header =
      if Keyword.get(opts, :header, true) do
        """
        id "#{id}"
        risk :medium
        wording given: "a person is leaving", when: "they are deactivated", then: "they are inactive"
        """
      else
        ""
      end

    """
    criterion :#{name} do
    #{header}
    #{lines}
    end
    """
  end

  @doc "A fresh module name under `prefix`."
  @spec fresh(module()) :: module()
  def fresh(prefix), do: Module.concat(prefix, "S#{System.unique_integer([:positive])}")

  @doc "Compiles `source`, recording source locations as `mix compile` does."
  @spec compile(String.t()) :: [module()]
  def compile(source) do
    Code.put_compiler_option(:debug_info, true)
    source |> Code.compile_string("spec_fixture.exs") |> Enum.map(&elem(&1, 0))
  end

  @doc "The 1-based line of the first line of `source` containing `text`."
  @spec line_of(String.t(), String.t()) :: pos_integer()
  def line_of(source, text) do
    source
    |> String.split("\n")
    |> Enum.find_index(&String.contains?(&1, text))
    |> Kernel.+(1)
  end
end
