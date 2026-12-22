defmodule AshAcceptance.SerialFilesGuardTest do
  # The checks are ScopedEnv.Guard.Case's (plain file reads, no database). Every list only
  # shrinks: make a file async, or move its write to ScopedEnv.Test, then delete its line.
  use ScopedEnv.Guard.Case,
    # Serial test files when the guard went in.
    serial_seed: ~w(
      test/ash_acceptance/adapters_test.exs
      test/live/splash_live_test.exs
      test/mix/attest_task_test.exs
      test/mix/attestation_flow_test.exs
      test/mix/bands_task_test.exs
      test/mix/certify_task_test.exs
      test/mix/no_network_test.exs
      test/mix/tasks_test.exs
    )
end
