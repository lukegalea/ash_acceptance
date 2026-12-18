defmodule AshAcceptance.Test.SettledJourneys do
  @moduledoc """
  Fixture: steps that end on the interaction a block observes after, and steps
  that go on past it, so their end-of-step snapshot is another screen.

    * `fill_then_submit`: open, fill, then submit, in one step (it goes on past
      the fill);
    * `open_then_fill`: open, then fill, in one step (it ends on the fill);
    * `open_only`: open;
    * `open_then_submit`: open, then submit;
    * `open_fill_open`: open, fill, open again: it ends on `open`;
    * `admin_then_member`: the admin opens, fills and submits; then a member
      opens and fills;
    * `admin_opens_member_fills`: the admin opens; a member opens and fills;
    * `two_screens`: open people, then open assets, in one step;
    * `fr_open_then_fill`, `fr_open_only`, `fr_fill_then_fill_again`: French
      runs (`fill_and_submit`, then `fill_again`);
    * `fr_open_fill_open`: open, fill, open again, in French.
  """

  use AshJourneys.Journeys,
    surfaces: AshAcceptance.Test.Surfaces,
    personas: AshAcceptance.Test.Personas,
    world: AshAcceptance.Test.World

  journey :fill_then_submit do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Add a person"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :fill_and_submit, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      submit "form.create"
      say "Add them."
    end
  end

  journey :open_then_fill do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Start adding a person"
    goal "The form is filled."
    outcome "The form is filled."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :look_and_fill, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      say "Look, then start typing."
    end
  end

  journey :open_only do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Open people"
    goal "People are listed."
    outcome "People are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :look, as: :admin do
      open :people
      say "Look."
    end
  end

  journey :open_then_submit do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Submit the form as it is"
    goal "The form is submitted."
    outcome "The form is submitted."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :open_and_submit, as: :admin do
      open :people
      submit "form.create"
      say "Submit it."
    end
  end

  journey :open_fill_open do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Start, then reopen people"
    goal "People are listed."
    outcome "People are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :start_then_reopen, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      open :people
      say "Start typing, then reopen the list."
    end
  end

  journey :admin_then_member do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "An admin adds; a member starts"
    goal "They are listed."
    outcome "They are listed."
    locales [:en]

    persona :admin, :tenant_admin
    persona :leaver, :member
    world bind: [admin: {:user, :admin}, leaver: {:user, "dana"}]

    step :admin_adds, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      submit "form.create"
      say "Add them."
    end

    step :member_fills, as: :leaver do
      open :people
      fill "form.create", email: "other@example.com"
      say "A member starts typing."
    end
  end

  journey :admin_opens_member_fills do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "An admin looks; a member starts"
    goal "People are listed."
    outcome "People are listed."
    locales [:en]

    persona :admin, :tenant_admin
    persona :leaver, :member
    world bind: [admin: {:user, :admin}, leaver: {:user, "dana"}]

    step :admin_looks, as: :admin do
      open :people
      say "Look."
    end

    step :member_fills, as: :leaver do
      open :people
      fill "form.create", email: "other@example.com"
      say "A member starts typing."
    end
  end

  journey :two_screens do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Look at people, then assets"
    goal "People are listed."
    outcome "People are listed."
    locales [:en]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :people_then_assets, as: :admin do
      open :people
      open :assets
      say "Look at people, then assets."
    end
  end

  journey :fr_open_then_fill do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Start adding a person, in French"
    goal "People are listed."
    outcome "People are listed."
    locales [:fr]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :look_and_fill, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      say "Look, then start typing."
    end
  end

  journey :fr_open_only do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Open people, in French"
    goal "People are listed."
    outcome "People are listed."
    locales [:fr]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :look, as: :admin do
      open :people
      say "Look."
    end
  end

  journey :fr_fill_then_fill_again do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Add a person, then fill again, in French"
    goal "People are listed."
    outcome "People are listed."
    locales [:fr]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :fill_and_submit, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      submit "form.create"
      say "Add them."
    end

    step :fill_again, as: :admin do
      fill "form.create", email: "other@example.com"
      say "Fill the form again."
    end
  end

  journey :fr_open_fill_open do
    version 1
    purpose [:acceptance]
    kind :how_to
    title "Start, then reopen people, in French"
    goal "People are listed."
    outcome "People are listed."
    locales [:fr]

    persona :admin, :tenant_admin
    world bind: [admin: {:user, :admin}]

    step :start_then_reopen, as: :admin do
      open :people
      fill "form.create", email: "new@example.com"
      open :people
      say "Start typing, then reopen the list."
    end
  end
end
