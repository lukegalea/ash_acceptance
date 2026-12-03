defmodule AshAcceptance.Evidence.Catalog do
  @moduledoc """
  A Gettext backend's catalogs, read as data: what each msgid is in a locale,
  and which msgids would be untranslated text there. It reads the `.po` files
  (`AshAcceptance.Vocabulary.msgids/1` finds them), never the running backend,
  so the answer does not depend on a process's locale or on a fallback.

    * `source_locale/1`: the backend's default locale. Its msgids are its text.
    * `translate/4`: a msgid in a locale: the msgid itself in the source
      locale, the locale's non-empty `msgstr` elsewhere, and `:unknown` when the
      locale has none (a missing translation is not the English text "being
      right").
    * `untranslated/2`: the msgids that, shown as they are in a locale, are
      untranslated: every msgid the locale has no `msgstr` for, or a `msgstr`
      that differs from it. A msgid translated as itself (a cognate such as
      "Description") is not in it.
  """

  @typedoc "msgid => msgstr (nil when empty), per domain, per locale."
  @type t :: %{
          source: String.t(),
          default_domain: String.t(),
          locales: %{String.t() => %{String.t() => %{String.t() => String.t() | nil}}},
          msgids: %{String.t() => MapSet.t(String.t())}
        }

  @doc "Reads the catalogs of `backend`."
  @spec load(module()) :: {:ok, t()} | {:error, String.t()}
  def load(backend) do
    with {:ok, msgids} <- AshAcceptance.Vocabulary.msgids(backend),
         {:ok, dir} <- AshAcceptance.Vocabulary.catalog_dir(backend) do
      locales =
        dir
        |> Path.join("*/LC_MESSAGES/*.po")
        |> Path.wildcard()
        |> Enum.sort()
        |> Enum.reduce(%{}, fn file, acc ->
          locale = file |> Path.dirname() |> Path.dirname() |> Path.basename()
          domain = Path.basename(Path.rootname(file))

          put_in(
            acc,
            [Access.key(locale, %{}), Access.key(domain, %{})],
            Map.merge(get_in(acc, [locale, domain]) || %{}, entries(file))
          )
        end)

      {:ok,
       %{
         source: source_locale(backend),
         default_domain: default_domain(backend),
         locales: locales,
         msgids: msgids
       }}
    end
  end

  defp entries(file) do
    file
    |> Expo.PO.parse_file!()
    |> Map.fetch!(:messages)
    |> Enum.flat_map(fn
      %Expo.Message.Singular{msgid: id, msgstr: str} ->
        str = IO.iodata_to_binary(str)
        [{IO.iodata_to_binary(id), if(str == "", do: nil, else: str)}]

      _plural ->
        []
    end)
    |> Map.new()
  end

  @doc "The backend's default locale: the language its msgids are written in."
  @spec source_locale(module()) :: String.t()
  def source_locale(backend) do
    if function_exported?(backend, :__gettext__, 1),
      do: backend.__gettext__(:default_locale) || "en",
      else: "en"
  rescue
    _ -> "en"
  end

  defp default_domain(backend) do
    backend.__gettext__(:default_domain) || "default"
  rescue
    _ -> "default"
  end

  @doc """
  A msgid in `locale` (see the moduledoc), in `domain`. With no domain, as the
  spec verifier reads `t(msgid)`: the default domain when it has the msgid,
  else the one domain that does (two such domains: `:unknown`).
  """
  @spec translate(t(), String.t(), String.t() | nil, String.t()) :: {:ok, String.t()} | :unknown
  def translate(catalog, locale, domain, msgid) do
    case domain_of(catalog, domain, msgid) do
      nil -> :unknown
      _domain when locale == catalog.source -> {:ok, msgid}
      domain -> translated(get_in(catalog.locales, [locale, domain, msgid]))
    end
  end

  defp domain_of(catalog, nil, msgid) do
    if has?(catalog, catalog.default_domain, msgid) do
      catalog.default_domain
    else
      case for({d, ids} <- catalog.msgids, MapSet.member?(ids, msgid), do: d) do
        [domain] -> domain
        _none_or_many -> nil
      end
    end
  end

  defp domain_of(catalog, domain, msgid), do: if(has?(catalog, domain, msgid), do: domain)

  defp has?(catalog, domain, msgid),
    do: MapSet.member?(Map.get(catalog.msgids, domain, MapSet.new()), msgid)

  defp translated(nil), do: :unknown
  defp translated(text), do: {:ok, text}

  @doc """
  The msgids that would be untranslated text in `locale` (see the moduledoc),
  every domain. Empty in the source locale, whose msgids are its text.
  """
  @spec untranslated(t(), String.t()) :: MapSet.t(String.t())
  def untranslated(%{source: locale}, locale), do: MapSet.new()

  def untranslated(catalog, locale) do
    for {domain, ids} <- catalog.msgids,
        msgid <- ids,
        msgid != "",
        msgstr = get_in(catalog.locales, [locale, domain, msgid]),
        msgstr != msgid,
        into: MapSet.new(),
        do: msgid
  end
end
