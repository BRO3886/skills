#!/usr/bin/env bash
# Print metadata (NO transcript) for one or more YouTube videos as TSV.
# The coordinator runs this once on the curated shortlist: search already returns
# duration + view_count, this adds likes and the provenance fields the reader
# needs. Downloads no captions.
# Columns: video_id <TAB> duration_seconds <TAB> view_count <TAB> like_count <TAB> title
#          <TAB> channel_follower_count <TAB> upload_date <TAB> ai_disclosure <TAB> course_funnel
# ai_disclosure and course_funnel are yes/no/NA keyword matches over the title and
# description. They are hints: "no" only means nothing was disclosed, and "yes" can
# be the video's topic (a tutorial about text-to-speech also matches).
# Usage: video-metrics.sh <url-or-id> [url-or-id ...]
#
# Optional env:
#   YT_DLP_COOKIES_FROM_BROWSER=chrome   # pass browser cookies to dodge bot walls
#                                        # (needed from datacenter/CI IPs)
set -euo pipefail

if [[ $# -eq 0 || "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "Usage: video-metrics.sh <url-or-id> [url-or-id ...]"
  echo "Prints TSV: video_id<TAB>duration_seconds<TAB>view_count<TAB>like_count<TAB>title<TAB>channel_follower_count<TAB>upload_date<TAB>ai_disclosure<TAB>course_funnel"
  echo "Drop shorts by filtering duration_seconds (e.g. < 180). Missing fields print as NA."
  [[ $# -eq 0 ]] && exit 1 || exit 0
fi

cookies=()
[[ -n "${YT_DLP_COOKIES_FROM_BROWSER:-}" ]] && cookies=(--cookies-from-browser "$YT_DLP_COOKIES_FROM_BROWSER")

flag_filter='
import json, re, sys

AI = re.compile(r"""
    text[- ]to[- ]speech | \btts\b | [a-z]+tts\b | \bkokoro\b | \beleven\s?labs\b
  | \bnotebook\s?lm\b | \bheygen\b | \bsynthesia\b
  | \bai[- ](?:generated|voice|voices|voiced|voiceover|narrat\w+|avatar)\b
  | \b(?:narrated|voiced|generated)\s(?:by|with|using)\s(?:an?\s)?ai\b
  | \b(?:synthetic|synthesi[sz]ed)\s(?:voice|voices|speech|narration)\b
  | \b(?:voice|narration)\ssynthesi[sz]ed\b | \bspeech\ssynthesis\b
  | \bvoice[- ]?overs?\b | \bmurf(?:\.|\s)?ai\b
  | \b(?:voices?|narration)\b[^.\n]{0,30}\b(?:made|created|produced)\s(?:by|with|using)\s(?:an?\s)?ai\b
  | \bai[- ]assisted\s(?:voice|narration)\b
""", re.I | re.X)

FUNNEL = re.compile(r"""
    \b(?:lesson|module)\s(?:\#?\d+|one|two|three|four|five|six|seven|eight|nine|ten)\b
  | \b(?:interview|learning|career|certification|course)\strack\b
  | \benrol(?:l|ls|led|ling|lment|ment)?\b | \bcohorts?\b(?!\sanaly)
  | (?<!\bof\s)\bcourses?\b(?!\sof\b) | \bboot\s?camp\b | \bmaster\s?class\b
""", re.I | re.X)

for line in sys.stdin:
    head, subs, date, desc = line.rstrip("\n").rsplit("\t", 3)
    vid, dur, views, likes, title = head.split("\t", 4)
    title = " ".join(title.split())
    try:
        desc = json.loads(desc)
    except ValueError:
        desc = None
    text = title + "\n" + (desc or "")
    miss = "NA" if desc is None else "no"
    flags = ["yes" if rx.search(text) else miss for rx in (AI, FUNNEL)]
    print(vid, dur, views, likes, title, subs, date, *flags, sep="\t", flush=True)
'

# description is printed as JSON so its newlines and tabs stay inside one field.
fmt=$'%(id)s\t%(duration)s\t%(view_count)s\t%(like_count)s\t%(title)s\t%(channel_follower_count)s\t%(upload_date)s\t%(description)j'
# --ignore-errors so one dead/private video doesn't abort the whole batch.
uvx yt-dlp@latest --skip-download --no-warnings --ignore-errors \
  --retries 3 --extractor-retries 3 --sleep-requests 1 \
  ${cookies[@]+"${cookies[@]}"} \
  --print "$fmt" "$@" | python3 -I -c "$flag_filter"
