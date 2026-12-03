defmodule AshAcceptance.Test.Asset do
  @moduledoc """
  Fixture: assets on a paged, sortable table with every anchor a step acts
  through (`AshA2ui.Manifest`'s `anchors`): a primary action, a column that
  reveals the rest of its values, two sortable columns, the pager, two presets
  the page draws as tabs, two cards, and the browser's history.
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
    attribute(:name, :string, public?: true, allow_nil?: false)

    attribute(:status, :atom,
      public?: true,
      default: :open,
      constraints: [one_of: [:open, :closed]]
    )

    attribute(:site, :string, public?: true)
    attribute(:site_count, :integer, public?: true, default: 1)
    attribute(:sites, {:array, :string}, public?: true, default: [])
    attribute(:archived, :boolean, public?: true, default: false)
  end

  actions do
    defaults([:read])

    read :current do
      filter expr(archived == false)
    end

    read :archived do
      filter expr(archived == true)
    end

    create :create do
      primary?(true)
      accept([:name, :status, :site, :site_count, :sites, :archived])
    end

    update :update do
      primary?(true)
      accept([:name])
    end
  end

  a2ui do
    surface_id "assets"
    title "Assets"

    query :assets_query do
      search_fields [:name]
      sortable [:name, :status]
      filters [:status]
      page_size 2
      default_sort name: :asc
      default_preset :current
      preset_picker false

      preset :current do
        read_action :current
      end

      preset :archived do
        read_action :archived
      end

      card :open do
        label "Open"
        filters status: [:open]
      end

      card :closed do
        filters status: [:closed]
      end
    end

    component :table, :assets do
      fields [:name, :status, :site, :site_count, :sites]
      read_action :current
      query :assets_query

      primary_action do
        label "Open"
      end

      column :site do
        more :site_count
        more_values :sites
      end
    end

    component :form do
      fields [:name]
      update_action :update
    end

    field :name do
      label "Name"
    end
  end
end
