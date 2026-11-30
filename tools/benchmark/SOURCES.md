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
