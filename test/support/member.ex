defmodule AshAcceptance.Test.Member do
  @moduledoc """
  Fixture: people with a lifecycle, shown on one A2UI table with row actions, and
  added through a form.
  """

  use Ash.Resource,
    domain: AshAcceptance.Test.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshA2ui]

  ets do
    private?(true)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:email, :string, public?: true, allow_nil?: false)

    attribute(:lifecycle_status, :atom,
      public?: true,
      constraints: [one_of: [:active, :inactive]],
      default: :active
    )

    create_timestamp(:created_on, public?: true)
  end

  actions do
    defaults([:read, create: [:email]])

    update :deactivate do
      accept([])
      change(set_attribute(:lifecycle_status, :inactive))
    end

    update :activate do
      accept([])
      change(set_attribute(:lifecycle_status, :active))
    end
  end

  a2ui do
    surface_id "people"
    title "People"

    component :table, :people do
      fields [:email, :lifecycle_status, :created_on]
      row_actions [:deactivate, :activate]
    end

    component :form do
      fields [:email]
      create_action :create
    end

    action :deactivate do
      label "Deactivate"
      visible_when lifecycle_status: :active
    end

    action :activate do
      visible_when lifecycle_status: :inactive
    end
  end
end
