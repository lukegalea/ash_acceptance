defmodule AshAcceptance.Test.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshAcceptance.Test.Member
  end
end
