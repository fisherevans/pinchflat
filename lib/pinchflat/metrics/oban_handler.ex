defmodule Pinchflat.Metrics.ObanHandler do
  @moduledoc """
  Translates Oban's built-in job telemetry into per-queue job metrics, giving free
  success/failure/duration coverage of every worker. Attached once at boot when metrics are
  enabled. Duration is emitted as a summed counter (`job.duration_ms.sum`) so an average can
  be derived in the backend as `sum / job.completed`.

  `job.failed` carries an `attempt` tag (`first` or `retry`) because Oban fires the exception
  event once per attempt, which makes a raw count of it a count of retries rather than of
  failing jobs. Alert on `attempt:first`.
  """

  alias Pinchflat.Metrics

  @handler_id "pinchflat-metrics-oban"
  @events [[:oban, :job, :stop], [:oban, :job, :exception]]

  def attach do
    :telemetry.attach_many(@handler_id, @events, &__MODULE__.handle_event/4, nil)
  end

  def handle_event([:oban, :job, :stop], measurements, %{job: job}, _config) do
    emit("job.completed", measurements, job)
  end

  # `job.failed` fires once per Oban *attempt*, not per failing job, so a single
  # permanently-dead video on a worker with max_attempts=20 can emit twenty events and
  # breach a threshold meant to catch systemic breakage. Three threshold moves (>2 -> >15
  # -> >75 -> >10) tried to out-size that amplification and none of them held, because the
  # number was never the variable (nottingham-cloud#232, nottingham-cloud#916). The
  # `attempt` tag makes both questions answerable from one metric: filter `attempt:first`
  # to count distinct failing jobs (what an alert wants), read `{*}` to see how hard they
  # are being retried.
  def handle_event([:oban, :job, :exception], measurements, %{job: job}, _config) do
    emit("job.failed", measurements, job, %{attempt: attempt_class(job)})
  end

  def handle_event(_event, _measurements, _meta, _config), do: :ok

  defp emit(name, measurements, job, extra_tags \\ %{}) do
    tags = %{queue: job.queue, worker: job.worker}
    Metrics.count(name, 1, Map.merge(tags, extra_tags))
    # Deliberately untagged with `attempt`: splitting the duration series would break the
    # `sum / job.completed` average documented in docs/metrics.md.
    Metrics.count("job.duration_ms.sum", duration_ms(measurements), tags)
  end

  # Oban sets `attempt` on every execution. Anything else is not an attempt we can place,
  # and calling it a retry would hide it from an alert scoped to `attempt:first`, so the
  # unknown case counts as the first attempt - loud rather than quiet.
  defp attempt_class(%{attempt: n}) when is_integer(n) and n > 1, do: "retry"
  defp attempt_class(_), do: "first"

  defp duration_ms(%{duration: duration}), do: System.convert_time_unit(duration, :native, :millisecond)
  defp duration_ms(_), do: 0
end
