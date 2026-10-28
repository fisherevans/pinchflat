defmodule Pinchflat.Metrics.ErrorClassifier do
  @moduledoc """
  Buckets a raw yt-dlp error string into a small, stable set of reasons so failures can be
  tagged and alerted on by cause (e.g. monitor `download.failed{reason:auth_needed}` to know
  when cookies/re-auth are needed). Reasons:

    :auth_needed   - bot/sign-in/age check; usually fixed by fresh cookies
    :members_only  - channel-members-only content
    :unavailable   - private/removed/region-blocked/taken down
    :rate_limited  - HTTP 429 / too many requests (possible IP throttling)
    :forbidden     - HTTP 403 / access denied
    :other         - anything else

  This is also the single source of truth for whether a failed download is worth retrying:
  `MediaDownloadWorker.action_on_error/1` treats `:auth_needed`, `:members_only` and
  `:unavailable` as terminal. It used to keep its own private list of error strings, the two
  lists drifted apart in both directions, and each gap cost a dead video twenty yt-dlp runs
  and a severity:high page (nottingham-cloud#916). Adding a wording here changes both the
  `reason` tag and the retry decision - that is deliberate.
  """

  @type reason :: :auth_needed | :members_only | :unavailable | :rate_limited | :forbidden | :other

  # YouTube has shipped three different sentences for "this video is gone" since August
  # 2026 - "Video unavailable", "This video is not available" and "This video is
  # unavailable" - so match the shape of the claim rather than enumerate the wordings.
  # Every enumeration of them has been one wording behind. The literal "video" has to come
  # before the claim, which keeps "requested format is not available" out of the bucket.
  @video_gone ~r/video (?:is )?(?:un|not )available/

  @spec classify(term()) :: reason()
  def classify(message) do
    msg = message |> to_string() |> String.downcase()

    cond do
      contains_any?(msg, ["sign in to confirm", "confirm you're not a bot", "confirm your age", "age-restricted"]) ->
        :auth_needed

      contains_any?(msg, ["available to this channel's members", "members-only", "members only"]) ->
        :members_only

      # A miss here is not cosmetic: `MediaDownloadWorker` reads this bucket to decide
      # retry-vs-terminal, so an unmatched dead video is retried twenty times and pages a
      # severity:high monitor (nottingham-cloud#232, nottingham-cloud#916).
      Regex.match?(@video_gone, msg) or
          contains_any?(msg, [
            "private video",
            "has been removed",
            "no longer available",
            "removed by the uploader",
            "available in your country"
          ]) ->
        :unavailable

      contains_any?(msg, ["http error 429", "too many requests"]) ->
        :rate_limited

      contains_any?(msg, ["http error 403", "forbidden", "access denied"]) ->
        :forbidden

      true ->
        :other
    end
  end

  defp contains_any?(message, needles), do: Enum.any?(needles, &String.contains?(message, &1))
end
