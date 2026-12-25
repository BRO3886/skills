---
name: youtube-transcript-research-dlp
description: Research a topic by reading many YouTube transcripts instead of watching the videos. Use when the user wants to research, learn about, or gather insights on a topic whose knowledge lives in talks, teardowns, interviews, or tutorials — product design, behavioural science, competitive/market analysis, marketing tactics, how-tos — even when they don't say "YouTube" or "transcript". A coordinator finds and curates videos, then fans out subagents to read transcripts in parallel and return cited findings. Best when watching several long videos by hand isn't worth the time.
allowed-tools: Bash(uvx *), Bash(bash *), Bash(cd /tmp*)
---

# YouTube transcript research (yt-dlp)

Research a topic by reading the transcripts of many YouTube videos, instead of watching them. A **coordinator** searches and curates the video set on metadata, then **fans out one subagent per angle** to pull transcripts, read them, and return tight cited syntheses. The coordinator never reads raw transcripts; subagents never see each other's.

The whole pipeline runs on `yt-dlp` (via `uvx`) — no API key, no account, no quota. It's a self-contained skill: drop the folder into any agent that can run shell commands and read its instructions.

## When to use / when not

- **Multi-angle sweep (this skill):** a real research question with several facets, where watching 80 min × 8+ videos isn't worth it. Use the coordinator + fan-out flow below.
- **Quick one-off:** if it's one narrow question and a handful of videos, skip the orchestration — one agent does search → pull → read inline. Don't spin up the fan-out for a 2-video lookup.

## Prerequisites

- **`uvx`** (ships with [`uv`](https://docs.astral.sh/uv/)) — runs `yt-dlp` on demand, nothing to install. The bundled scripts call `uvx yt-dlp@latest` so you're never on a stale build YouTube has already broken.
- **Bundled scripts** in this skill's `scripts/` directory: `yt-search.sh`, `yt-captions.sh`, `video-metrics.sh`, `clean-vtt.sh`.
- **A `<SKILL_DIR>` you can resolve to an absolute path.** Throughout this doc, replace `<SKILL_DIR>` with the absolute path to *this* skill folder. Subagents typically run from `/tmp` and cannot resolve relative `scripts/` paths, so always hand them the absolute path.

## Flow

### Phase 1 — Coordinator: discover + curate (metadata only)

1. **Define N disjoint angles.** Decompose the topic into non-overlapping facets. Each angle gets **3-5 query variations** (different phrasings surface different videos).

2. **Search each variation** (relevance order, which is YouTube's own default ranking):
   ```bash
   bash <SKILL_DIR>/scripts/yt-search.sh "<query>" 15
   ```
   TSV columns: `video_id  duration_seconds  view_count  channel  title`. Build URLs as `https://youtu.be/<video_id>`. Pool results across an angle's variations. This is a single search request per query — no per-video calls — so it's fast and unlikely to trip rate limits.

3. **Curate on metadata** — this is the coordinator's whole job. The search output already carries duration + views, so you can curate directly from it:
   - **Dedupe across angles** by `video_id` (a video belongs to one angle only).
   - **Drop shorts**: discard `duration_seconds < 180`.
   - **Assign** each surviving video to exactly one angle.
   - **Attach** `view_count` to each entry as *context*.
   - **Mark clickbait titles** with a soft `clickbait?` flag — telltales: numbered listicles ("7 Foods…"), urgency/timeline ("…FAST", "in 7 days", "300 to 100 in 5 days"), ALL-CAPS words, "Doctor Reveals", "#1", emoji, "…and you can too". This is a *context flag passed to the reader*, exactly like views — NOT a drop filter (clickbait titles often wrap real content; e.g. a "25 Foods… FAST" video can still have decent science). Judge the content, not the title.
   - Do **not** rank or gate on quality, and do **not** drop low-view videos (or clickbait-titled ones). Metrics and flags travel with the transcript so the reader can weigh them. Selection is by relevance + caption availability, capped at ~8-12 per angle, never by popularity or title style.

4. **Add provenance fields to the shortlist.** Once curated, run the metrics script once over the shortlist, including the backfill entries you hand to readers (not over every search hit, it does a per-video fetch):
   ```bash
   bash <SKILL_DIR>/scripts/video-metrics.sh <id> [<id> ...]
   ```
   Attach the `title` and `channel` from the search output plus `channel_follower_count`, `upload_date`, `ai_disclosure` and `course_funnel` to each read-list entry. These are context for the reader too: never drop a video on them here. They decide what a video may be used for in Phase 3, not whether it gets read.

### Phase 2 — Fan out: one subagent per angle (parallel)

Spawn one subagent per angle, each handed its assigned read-list (videoIds + the metadata from Phase 1). They run concurrently. Use Model Tier 1 for bounded transcript reading and summarising, upgrading a single angle to Model Tier 2 only if the output is thin, confused, or evidence-poor. When building each prompt, substitute the real absolute skill-directory path for `<SKILL_DIR>`. Prompt template:

```
You are researching ONE angle: "<angle>". Work the task directly — do NOT run
any session-init, onboarding, or setup routines; just do the research.

Read-list (video_id | title | channel | channel_subscribers | views | upload_date | clickbait? | ai_disclosure | course_funnel):
<the curated list for this angle>

For each video, pull the cleaned transcript in one step:
  bash <SKILL_DIR>/scripts/yt-captions.sh <video_id>
- It prints the cleaned transcript to stdout.
- If it exits non-zero / prints "NO_CAPTIONS", that video has no usable captions
  in any language — skip it and pull the next from the list (backfill).
- Transcripts come back in the video's ORIGINAL language (e.g. Hindi for many
  Indian-creator videos), not just English. Read non-English transcripts directly
  — do not skip a video for being in another language.

Then READ the transcripts and synthesise. Treat views as SOFT context, not
truth: a hugely popular video isn't automatically right, and a low-view one
isn't automatically wrong — but a video with almost no engagement is worth a
grain of salt. There are no dislike counts (YouTube removed them), so read
views as a weak engagement signal only.

A `clickbait?` flag is a yellow flag, not a verdict: read the video anyway, but
check whether the CONTENT delivers on the title or contradicts it. Clickbait
often signals oversimplification or an overclaimed timeline/effect-size — call
out specifically where the content fails to back the title (e.g. a "lower X in 7
days" video whose own transcript admits it takes weeks).

PROVENANCE. Correct content is not the same as a trustworthy source, so judge
the source separately. For EVERY video write one provenance line that answers:
- presenter: a named person (who, and their role if stated) or anonymous. Check
  the title and channel as well as the transcript: people on their own channel
  often never say their name, so a channel named after a real person names the
  presenter. A brand, topic or persona channel name does not.
- evidence: first-hand (real runs, production experience, their own system or
  paper) or summarising others.
- numbers: from a real system, from a toy or fictional one, or none. "Real runs"
  on an invented app or a handful of hand-made examples are still toy numbers.
- funnel: yes or no. Is the video mainly a lesson in, or an ad for, a course or
  product?

Then assign exactly one tier. Check in this order, the first match wins:
1. Primary: the author of the work being discussed, a named practitioner
   reporting first-hand experience, a conference talk, or an official channel.
   A small channel, low views or a course link does not demote these.
2. Unverified: any one of these is enough: anonymous or synthetic voice, a tiny
   channel (under about 1000 subscribers), numbers that come only from a toy or
   fictional setup, or a video that is mainly a funnel.
3. Secondary: a named person or established organisation explaining work that is
   not their own, or giving general advice without showing first-hand evidence.
If none fits, use Unverified.

Reading the metadata: ai_disclosure=yes means the title or description mentions a
synthetic voice or AI generation, so treat the voice as synthetic unless voice
tech is simply the video's topic. ai_disclosure=no proves nothing, most synthetic
voices are never disclosed. course_funnel=yes is a keyword hit, confirm it against
the transcript. A missing or NA field is unknown: judge from the transcript.

An Unverified video is still worth reading and citing as corroboration, but never
recommend it as a top pick, something to watch, or a spec to build from.
For a Primary or Secondary video, decide on what it does cover. Covering only
part of the angle, a vendor's perspective or some dated examples are caveats to
state, not reasons to hold it back: the coordinator combines several videos. Do
hold it back if it is off the angle, wrong on something central, or mostly
promotion.

Return: key insights, each with a (title + URL + views + tier) citation, the
provenance line for each video, and a flag on anything that reads as marketing
fluff or whose content didn't live up to a clickbait title. End with two lines:
READ: <video_ids you actually pulled a transcript for, comma-separated>
PROVENANCE: <video_id=tier for each of those videos, comma-separated>
The coordinator uses READ to total watch-time saved and PROVENANCE to decide what
can be recommended.
```

### Phase 3 — Coordinator: consolidate

Merge the per-angle briefs into the final deliverable, preserving citations. The deliverable is **whatever the user asked for** — a written answer in the reply, or a file at a path the user specifies. Don't assume any particular notes system or write location; if the user wants it saved, use the path they gave.

**Apply the tiers.** Collect the `PROVENANCE:` lines from every brief.
- **Unverified** videos may not be a top pick, a "watch" item or a "build spec". List them only as corroboration, next to a Primary or Secondary source that makes the same point. If a claim rests on Unverified videos alone, say so.
- **Every recommended video** shows its channel, subscribers, views, upload date and tier, for example: `Title (Channel, 15.9K subs, 89K views, 2023-10-12, Primary)`.
- If an angle has no Primary or Secondary video, say that instead of promoting an Unverified one.

**Then report watch-time saved.** Gather the `READ:` ids from every angle, dedupe, and sum the `duration_seconds` those videos already carry from `yt-search.sh` (you have them in context — don't re-fetch). Sum with python and close the deliverable with one line: `Read N videos — saved Xh Ym of watch time` (the runtime you'd have spent watching). Count each video once; exclude caption-less skips. Example: `python3 -c "s=[1095,3753,608]; t=sum(s); print(f'{t//3600}h {t%3600//60}m')"`.

## Gotchas

- **Search ranking is relevance, not view count.** `ytsearch` uses YouTube's default search-page ordering, which is tuned for topical fit — that's what research wants. Don't try to re-sort by popularity; it biases toward big channels and off-topic virality.
- **Shorts must be filtered by duration** (`< 180s`) — search exposes no duration filter, and shorts now run up to 3 minutes, so a `< 60s` cutoff isn't enough. `duration_seconds` comes straight from `yt-search.sh`.
- **Metrics are context, never a gate on reading.** Don't rank or pre-filter videos by views: that kills the underrated gem, which is exactly what good research finds. Pass the numbers to the reader as soft signal. The provenance tier is a separate thing: it limits what a video can be recommended as, not whether it is read.
- **Correct content is not provenance.** A synthetic-voice lesson on a tiny channel can get every formula right and still be a poor "build spec": its numbers come from a toy setup and nobody named stands behind them. Tier the source, not only the claims.
- **`ai_disclosure` only catches voices the creator discloses.** Most synthetic narration is never declared, and the flag reads nothing but the title and description. Channel size is the backstop: treat an anonymous presenter on a tiny channel as Unverified even when the flag says `no`.
- **Clickbait is a soft signal too, not a drop filter.** Flag clickbait titles (listicles, "…FAST", "in 7 days", ALL-CAPS, "Doctor Reveals", emoji) and pass the flag to the reader — but never exclude a video on its title alone. A clickbait wrapper can still hold real content; the subagent's job is to check whether the transcript backs the title and flag where it doesn't. Title style ≠ content quality.
- **Most videos lack usable auto-subs.** Curate ~8-12 per angle but keep the rest as backfill; subagents skip caption-less ones and pull the next.
- **Coordinator stays out of transcript bodies.** It curates on metadata (small) only. Reading raw transcripts is the subagent's job — keep them out of the coordinator's context so it can hold many angles.
- **Blocking / sandboxed environments — read this before running in the cloud.** YouTube throttles and bot-walls `yt-dlp` based on **IP reputation**, not on Docker per se:
  - **Local / residential machine** (a laptop, or a container NAT'd behind a home IP): usually works out of the box. This is the intended environment.
  - **Datacenter IPs — cloud VMs, CI runners, containers on cloud hosts:** frequently hit `"Sign in to confirm you're not a bot"` or HTTP 429, often on the first request. There is no zero-config fix for this.
  - **Mitigations**, most effective first:
    1. **Cookies** — set `YT_DLP_COOKIES_FROM_BROWSER=chrome` (or `firefox`, `safari`, …) before running; the scripts pass `--cookies-from-browser` through. Authenticated cookies are the single most reliable way past the bot wall. Cookies are personal — never commit them or bundle them in a shared copy of this skill.
    2. **Stay current** — the scripts already use `uvx yt-dlp@latest`; don't pin an old yt-dlp.
    3. **Switch player client** — for stubborn blocks, add `--extractor-args "youtube:player_client=android,web_safari"` to the yt-dlp calls.
    4. **Back off** — the scripts already set `--retries`/`--sleep-requests`; raise them if you're pulling many videos in a burst.
- **`yt-dlp` updates fix breakage.** When YouTube changes its player internals, an older yt-dlp silently stops extracting until it's updated — `uvx yt-dlp@latest` is what keeps the scripts working across those changes.

## Available scripts

All live in `<SKILL_DIR>/scripts/` — reference them by absolute path (a subagent's cwd is never the skill dir). All accept the optional `YT_DLP_COOKIES_FROM_BROWSER` env var.

- **`yt-search.sh "<query>" [max]`** — searches YouTube via yt-dlp (no API key/quota/account). TSV of `video_id, duration_seconds, view_count, channel, title`. One request per query. The coordinator's discovery + curation input.
- **`yt-captions.sh <id-or-url>`** — pulls the video's **original-language** subtitles (detects the language, prefers manual then auto, falls back to English) and prints the **cleaned** transcript to stdout in one step (download + clean combined). Uses the `android_vr` player client to dodge the JS-challenge that caused false `NO_CAPTIONS`. Exit 2 + `NO_CAPTIONS` only if no captions exist in any language. The subagent's per-video call.
- **`video-metrics.sh <url-or-id> ...`**: TSV of `video_id, duration_seconds, view_count, like_count, title, channel_follower_count, upload_date, ai_disclosure, course_funnel` via yt-dlp. The last two are `yes`/`no`/`NA` keyword matches over the title and description. A heavier per-video fetch, so run it once on the curated shortlist, not on every search hit. Needs `python3`.
- **`clean-vtt.sh <file.vtt>`** — strips VTT tags, timestamps, headers and dedupes auto-sub repeats; prints clean transcript to stdout. Underlies `yt-captions.sh`; call it directly only if you pulled a `.vtt` yourself.

## Checklist

- [ ] Angles defined, disjoint, 3-5 query variations each
- [ ] Searched by relevance via `yt-search.sh`; candidates pooled per angle
- [ ] Deduped across angles; shorts (<180s) dropped using `duration_seconds`
- [ ] Each video assigned to one angle, views + clickbait? flag attached as context (never used to drop)
- [ ] `video-metrics.sh` run on the shortlist; subscribers, upload date, `ai_disclosure`, `course_funnel` attached
- [ ] One subagent per angle, parallel, given its read-list + absolute `<SKILL_DIR>`
- [ ] Subagents pull cleaned transcripts via `yt-captions.sh`, skip caption-less + backfill
- [ ] Every brief ends with a `PROVENANCE:` line; no Unverified video is a top pick, "watch" item or "build spec"
- [ ] Every recommended video shows channel, subscribers, views, upload date and tier
- [ ] Briefs consolidated with citations preserved, written to wherever the user asked
- [ ] Watch-time saved reported — summed `duration_seconds` of videos actually read, shown as `Xh Ym`

## Agent Model Cost Matrix

Use capability tiers instead of provider-specific model names. These are model tiers, unrelated to the provenance tiers above:

| Model tier | Cost | Use for |
| --- | --- | --- |
| Tier 1 | Low | Transcript reading, bounded extraction, simple synthesis with citations |
| Tier 2 | Standard | Cross-angle reconciliation, contradiction handling, messy multilingual transcripts |
| Tier 3 | Highest | Rarely needed here; use only for high-stakes claims where mistakes carry material risk |
