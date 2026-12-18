defmodule AshAcceptance.Test.Surfaces do
  @moduledoc false
  @behaviour AshJourneys.SurfaceRegistry

  @impl true
  def surface(:people), do: %{ui: AshAcceptance.Test.Member}
  def surface(:assets), do: %{ui: AshAcceptance.Test.Asset}
  def surface(:home), do: %{ui: nil}
  def surface(:sign_in), do: %{ui: nil}
  def surface(_id), do: nil
end

defmodule AshAcceptance.Test.Personas do
  @moduledoc false
  @behaviour AshJourneys.Persona

  @impl true
  def actor(_role, name, bindings), do: Map.fetch(bindings, name)

  @impl true
  def roles, do: [:tenant_admin, :member]
end

defmodule AshAcceptance.Test.World do
  @moduledoc false
  @behaviour AshJourneys.World

  @impl true
  def seed(_world, _opts), do: {:ok, %{}}

  @impl true
  def pin_timestamps(_bindings, _clock, _pins), do: :ok

  @impl true
  def fixtures, do: [{:user, :admin}, {:user, "dana"}, {:user, "sam"}, {:team, :platform}]
end

defmodule AshAcceptance.Test.BarePersonas do
  @moduledoc false
  # Declares no roles (`AshJourneys.Persona.roles/0` is optional).
  @behaviour AshJourneys.Persona

  @impl true
  def actor(_role, name, bindings), do: Map.fetch(bindings, name)
end

defmodule AshAcceptance.Test.BareWorld do
  @moduledoc false
  # Declares no fixtures (`AshJourneys.World.fixtures/0` is optional).
  @behaviour AshJourneys.World

  @impl true
  def seed(_world, _opts), do: {:ok, %{}}

  @impl true
  def pin_timestamps(_bindings, _clock, _pins), do: :ok
end

defmodule AshAcceptance.Test.Gettext do
  @moduledoc false
  use Gettext.Backend, otp_app: :ash_acceptance, priv: "test/support/gettext"
end

defmodule AshAcceptance.Test.CaGettext do
  @moduledoc false
  # The same catalogs as `AshAcceptance.Test.Gettext`, French filed as `fr_CA`.
  use Gettext.Backend, otp_app: :ash_acceptance, priv: "test/support/gettext_ca"
end

defmodule AshAcceptance.Test.LostGettext do
  @moduledoc false
  # A backend whose catalogs are nowhere to be found.
  use Gettext.Backend, otp_app: :ash_acceptance, priv: "test/support/no_such_gettext"
end
