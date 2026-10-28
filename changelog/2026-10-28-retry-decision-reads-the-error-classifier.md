# The retry decision reads the error classifier, and job.failed names the attempt

**Date:** 2026-10-28
**Type:** fix
**Version:** v2026.1028.1
**Author:** claude-code

## What changed

`MediaDownloadWorker.action_on_error/1` no longer keeps its own list of yt-dlp error strings.
It asks `Pinchflat.Metrics.ErrorClassifier` for the cause and treats `:auth_needed`,
`:members_only` and `:unavailable` as terminal; `:rate_limited`, `:forbidden` and `:other`
keep retrying. The classifier's `:unavailable` bucket now matches the shape of the claim
(`~r/video (?:is )?(?:un|not )available/`) instead of enumerating YouTube's wordings.

`job.failed` gained an `attempt` tag (`first` or `retry`). `job.duration_ms.sum` deliberately
did not, so the documented `sum / job.completed` average is unchanged.

## Why

A single permanently-dead video (`HzzVB34uWek`, media item 148919) burned 11 of its 20 Oban
attempts on the night of 2026-10-28 and paged nottingham-cloud's severity:high
`Pinchflat background jobs failing` monitor. YouTube had reworded the error again - to
`This video is unavailable`, which contains neither `Video unavailable` nor
`This video is not available`, the two literals the worker matched on.

That is the fourth page from this one cause and the second rewording in two months
(nottingham-cloud#232 was the first). The two lists had also drifted apart in **both**
directions: the classifier knew `this video is unavailable` and the worker did not, while the
worker knew `This video is not available` and the classifier did not - so since v2026.902.3
every such failure has also been tagged `download.failed{reason:other}` instead of
`unavailable`. One list, consulted by both, is the only arrangement where that cannot recur.

The `attempt` tag is the other half, and it matters more than the string fix. Counting Oban
exception events counts _attempts_, so one dead video can emit twenty of them - which is how
a benign item breaches a threshold meant to catch systemic breakage. The threshold has been
moved three times (`>2` -> `>15` -> `>75` -> `>10`) chasing that amplification and no value
could have held, because the number was never the variable. Scoped to `attempt:first`, the
alert counts distinct failing jobs: the next unrecognised wording costs wasted retries, not
a page.

v2026.1028.0 carried the same code but was tagged with two markdown files prettier rejects,
so its CI run is red; v2026.1028.1 is that formatting plus this note, and is the tag to
deploy. `mix check` locally does not reach prettier without `yarn install` first.

## Context / alternatives

- **Not a fourth literal.** Adding `This video is unavailable` to the worker's list would
  have fixed tonight and guaranteed a fifth page. The classifier already existed as the
  right home for this knowledge; the worker was simply not using it.
- **Age gates are now terminal.** `:auth_needed` includes `confirm your age` /
  `age-restricted`, which the worker's old list did not, so those used to burn the full
  ladder. Twenty attempts cannot pass an age gate. The cookie-recovery path in
  `media_downloader.ex` still runs first and is untouched.
- **The terminal default is deliberate.** A wrongly-terminal error is re-attempted at the
  next indexing pass; a wrongly-retryable one costs twenty yt-dlp invocations and an alert.
  So anything the classifier can name as a property of the video stops, and the
  unclassified `:other` keeps retrying - that is where a genuine transient fault lands.
- **`max_attempts: 20` left alone.** It is upstream's default, and with the amplification
  no longer reaching the metric it costs wasted work rather than a false alarm.
- **The tag, not a new metric name.** `job.failed{*}` keeps its meaning and the existing
  dashboard panel is unaffected; the alert gets a filter. A new metric would have been
  invisible until the image deployed.
