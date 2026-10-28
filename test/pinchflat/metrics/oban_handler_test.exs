defmodule Pinchflat.Metrics.ObanHandlerTest do
  use ExUnit.Case, async: false

  import Mox

  alias Pinchflat.Metrics.Buffer
  alias Pinchflat.Metrics.ObanHandler

  setup :set_mox_global
  setup :verify_on_exit!

  setup do
    prev_enabled = Application.get_env(:pinchflat, :metrics_enabled)
    prev_backend = Application.get_env(:pinchflat, :metrics_backend)
    Application.put_env(:pinchflat, :metrics_enabled, true)
    Application.put_env(:pinchflat, :metrics_backend, MetricsBackendMock)

    on_exit(fn ->
      Application.put_env(:pinchflat, :metrics_enabled, prev_enabled)
      Application.put_env(:pinchflat, :metrics_backend, prev_backend)
    end)

    start_supervised!({Buffer, flush_interval: 60_000})
    stub(MetricsBackendMock, :ship_events, fn _ -> :ok end)
    stub(MetricsBackendMock, :ship_logs, fn _ -> :ok end)
    :ok
  end

  defp job(attempt \\ 1),
    do: %Oban.Job{queue: "media_fetching", worker: "Pinchflat.Downloading.MediaDownloadWorker", attempt: attempt}

  defp measurements, do: %{duration: System.convert_time_unit(250, :millisecond, :native)}

  test "a job stop emits job.completed + duration tagged by queue/worker" do
    parent = self()
    expect(MetricsBackendMock, :ship_series, fn points -> send(parent, {:series, points}) && :ok end)

    ObanHandler.handle_event([:oban, :job, :stop], measurements(), %{job: job()}, nil)
    Buffer.flush()

    assert_receive {:series, points}
    completed = Enum.find(points, &(&1.name == "job.completed"))
    duration = Enum.find(points, &(&1.name == "job.duration_ms.sum"))

    assert completed.value == 1
    assert "queue:media_fetching" in completed.tags
    assert "worker:Pinchflat.Downloading.MediaDownloadWorker" in completed.tags
    assert duration.value == 250
  end

  test "a job exception emits job.failed tagged attempt:first on the first attempt" do
    parent = self()
    expect(MetricsBackendMock, :ship_series, fn points -> send(parent, {:series, points}) && :ok end)

    ObanHandler.handle_event([:oban, :job, :exception], measurements(), %{job: job()}, nil)
    Buffer.flush()

    assert_receive {:series, points}
    failed = Enum.find(points, &(&1.name == "job.failed"))

    assert failed.value == 1
    assert "attempt:first" in failed.tags
  end

  test "a retry exception is tagged attempt:retry so an alert can exclude it" do
    # The whole point of the tag: one dead video on max_attempts=20 must not be able to
    # breach a threshold meant for systemic breakage. See nottingham-cloud#916.
    parent = self()
    expect(MetricsBackendMock, :ship_series, fn points -> send(parent, {:series, points}) && :ok end)

    ObanHandler.handle_event([:oban, :job, :exception], measurements(), %{job: job(7)}, nil)
    Buffer.flush()

    assert_receive {:series, points}
    failed = Enum.find(points, &(&1.name == "job.failed"))

    assert "attempt:retry" in failed.tags
    refute "attempt:first" in failed.tags
  end

  test "the duration series is not split by attempt" do
    # `sum / job.completed` is the documented way to get an average duration, so the
    # duration counter must keep the same tag set on success and on failure.
    parent = self()
    expect(MetricsBackendMock, :ship_series, fn points -> send(parent, {:series, points}) && :ok end)

    ObanHandler.handle_event([:oban, :job, :exception], measurements(), %{job: job(3)}, nil)
    Buffer.flush()

    assert_receive {:series, points}
    duration = Enum.find(points, &(&1.name == "job.duration_ms.sum"))

    assert duration.tags == ["queue:media_fetching", "worker:Pinchflat.Downloading.MediaDownloadWorker"]
  end
end
