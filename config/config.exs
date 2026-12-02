import Config

# The package needs no configuration. A host names its criteria modules:
#
#     config :ash_acceptance, specs: [MyApp.Acceptance.Offboarding]
#
# and the journeys the plan matches them against are ash_journeys' own
# `config :ash_journeys, journeys: [...]`.
if config_env() == :test do
  config :ash, default_string_length_count: :codepoints
end
