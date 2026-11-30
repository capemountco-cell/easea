# Benchmark sources

The benchmark cases in `apple/Packages/EaseaCore/Benchmark/cases/` are derived (transcripts, word
timings and loudness only; no audio or video is stored) from the first 150 seconds of these openly
licensed videos on the Internet Archive:

| Case prefix | Video | Creator | License |
|---|---|---|---|
| randomforum_vlog8 | https://archive.org/details/RandomForumVimeoShow-Vlog8 | RandomForum Vimeo | CC0 1.0 |
| superrandom_update | https://archive.org/details/SuperRandomforum-VlogUpdateMay13th2014-11.34AM | Super RandomForum | Public Domain Mark 1.0 |
| yogayak_day15 | https://archive.org/details/Yogayak-40DayWaterFastVlogDay15653 | Yogayak | CC BY-SA 2.0 |
| timherron_vlog3 | https://archive.org/details/TimHerronVlogofTimHerronMagnusThrice | Tim Herron | CC BY-SA 2.5 |
| bwolf_update | https://archive.org/details/6.-bwolf-the-wolf-an-update-channel-update | BwolfTheWolf | CC BY 4.0 |

Each case adds known mistakes (false starts with a retake, long pauses) to the real speech, then
re-transcribes it with faster-whisper; `<case>.truth.json` records what should be kept and removed.
Recreate with `make_cases.py` (see its header).

## Style references

`apple/Packages/EaseaCore/Benchmark/targets/ugc-speech.json` holds pacing targets measured (by
`style_stats.py`; only numbers are stored) from these CC BY 3.0 short-form videos, as mirrored on the
Internet Archive:

| Video | Creator | Views at archiving |
|---|---|---|
| [My leg stump's new costume!](https://archive.org/details/youtube-EALzXkSv5l8) | Footless Jo | 44.8M |
| [#TheSero with Elle Edwards](https://archive.org/details/youtube-vt7kESWh8Z4) | Samsung | 18.9k |
| [SuperSaf approved Neo QLED 8K TV](https://archive.org/details/youtube-j0CBpjS9aaQ) | Samsung | 17.6k |
| [You don't know till you Dan O: Spicy Chicken Sandwich](https://archive.org/details/youtube-8Tlam5BARMo) | Dan-O's Seasoning | 5.7k |

Provisional: four videos is a thin sample. Add more references and rerun `style_stats.py` to firm it up.
