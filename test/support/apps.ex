defmodule AshAcceptance.Test.SecondSurfaces do
  @moduledoc false
  # The surfaces of a second app, one that is not drawn with A2UI.
  @behaviour AshJourneys.SurfaceRegistry

  @impl true
  def surface(:item), do: %{ui: nil}
  def surface(:items), do: %{ui: nil}
  def surface(_id), do: nil
end

defmodule AshAcceptance.Test.AppProbe do
  @moduledoc false
  # The journeys' answer to `await`. The tests never walk a journey; they read
  # what a run recorded.
  @behaviour AshJourneys.Probe

  @impl true
  def visible(_app, _kind, _record, _context), do: :visible

  @impl true
  def kinds, do: [:user]
end

defmodule AshAcceptance.Test.AppJourneys do
  @moduledoc """
  Fixture: journeys walking two apps, one drawn with A2UI (`:main`, the
  default) and one addressed by DOM anchors (`:second`).
  """

  use AshJourneys.Journeys,
    apps: [
      main: [surfaces: AshAcceptance.Test.Surfaces],
      second: [
        surfaces: AshAcceptance.Test.SecondSurfaces,
        anchors: {AshJourneys.Anchors.Dom, manifest: "test/fixtures/dom_anchors/second.json"}
      ]
    ],
    default_app: :main,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World,
    probe: AshAcceptance.Test.AppProbe

  journey :edit_in_the_second_app do
    version 1
    purpose [:acceptance]
    title "An edit in the second app is seen in the main one"
    goal "The admin changes a person in the second app."
    outcome "The main app shows it."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}, person: {:user, "dana"}]

    step :find, as: :admin do
      open :people
    end

    step :edit, as: :admin, in: :second do
      open :item
      fill "item.title", with: "Renewed"
      click "item.save"
      expect request: {:graphql, "UpdateItem", :mutation}
    end

    step :seen, as: :admin do
      await visible: {:user, :person}, within: 5_000
      open :people
    end
  end

  journey :save_in_the_main_app do
    version 1
    purpose [:acceptance]
    title "The same save, in the main app"
    goal "The admin saves in the main app."
    outcome "Saved."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}, person: {:user, "dana"}]

    step :open_people, as: :admin do
      open :people
    end
  end
end

defmodule AshAcceptance.Test.AppsSpec do
  @moduledoc "Fixture: criteria about two apps, in the apps' vocabulary."

  use AshAcceptance.Spec,
    apps: [
      main: [surfaces: AshAcceptance.Test.Surfaces],
      second: [surfaces: AshAcceptance.Test.SecondSurfaces]
    ],
    default_app: :main,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  item "APP-1" do
    title "An edit in the second app"
    locales [:en]
  end

  criterion :the_save_is_sent do
    id "APP-1/AC-1"
    risk :medium
    deterministic(true)

    wording given: "a person",
            when: "the admin saves them in the second app",
            then: "the save is sent and answered"

    as :tenant_admin
    app(:second)
    given fixtures: [{:user, "dana"}]
    act click: {:item, "item.save"}

    observe do
      request {:graphql, "UpdateItem", :mutation}
    end
  end

  criterion :the_server_handles_the_save do
    id "APP-1/AC-2"
    risk :high
    deterministic(true)

    wording given: "a person",
            when: "the admin saves them in the second app",
            then: "the second app's server handles the save"

    as :tenant_admin
    app(:second)
    given fixtures: [{:user, "dana"}]
    act click: {:item, "item.save"}

    observe do
      served({:graphql, "UpdateItem", :mutation})
    end
  end

  criterion :the_main_app_sees_it do
    id "APP-1/AC-3"
    risk :high
    deterministic(true)

    wording given: "a person saved in the second app",
            when: "the admin opens the main app",
            then: "the main app sees the change within five seconds"

    as :tenant_admin
    app(:second)
    given fixtures: [{:user, "dana"}]
    act click: {:item, "item.save"}

    observe app: :main, after: [open: :people] do
      visible({:user, "dana"}, within: 5_000)
    end
  end

  criterion :people_open_in_the_main_app do
    id "APP-1/AC-4"
    risk :low
    deterministic(true)
    wording given: "an admin", when: "they open people", then: "they land on people"
    as :tenant_admin
    given fixtures: [{:user, "dana"}]
    act open: :people

    observe do
      lands_on :people
    end
  end
end
