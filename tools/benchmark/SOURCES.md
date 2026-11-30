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

Since v4, each false start is re-spoken rather than copied: rubberband changes its speed (±15%),
pitch (±1 semitone, formants kept) and level (±3 dB), so audio matching can't win just because two
takes are the same samples. Real retakes differ more (wording, emphasis), so treat acoustic scores as
an upper bound. Cases also store a 16-band spectrum (`features.py`) for acoustic retake detection;
`acoustic.py` mirrors the app's detector for tuning.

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

## Long-form style references

`Benchmark/targets/long-form.json` holds pacing targets from the first 3 minutes of these CC BY 3.0
videos (Internet Archive mirrors; only numbers are stored). Speech-led ones (100+ words/min) set the targets.

| Video | Creator | Views at archiving |
|---|---|---|
| [$900 "Custom Gaming Computer" SCAM](https://archive.org/details/youtube-4fK-0A7j-GY) | KristoferYee | 1,015,326 |
| [DEALERS CAN'T SELL THEIR CARS, TRUCKS, SUV's! Dealers are admitting the Car Market is collapsing!](https://archive.org/details/youtube-4fMr1xRI5Vw) | Kevin Hunter The Homework Guy | 126,974 |
| [Xiaomi Oclean X Touchscreen Toothbrush Review- 360º VR](https://archive.org/details/youtube-4vNklUBF0c8) | Naomi 'SexyCyborg' Wu | 1,454,550 |
| [I Tested All 3 Airline Alliances. Only One Is Worth It](https://archive.org/details/youtube-6qu5hUosBAY) | MilesAhead | 145,280 |
| [DJI Osmo Pocket Tested in Tokyo (Courtesy GeekBuying)](https://archive.org/details/youtube-8IagZskMGds) | Naomi 'SexyCyborg' Wu | 270,938 |
| [What's New in Blender 3.1 in Five Minutes](https://archive.org/details/youtube-BCi0QRM1ADY) | Blender | 393,275 |
| [The Freestyle x SUGA: How SUGA spends his days off / Samsung](https://archive.org/details/youtube-I2HFUU8RcMM) | Samsung | 105,878 |
| [8 Signs Someone Has A Secret Crush On You](https://archive.org/details/youtube-L9usvX_IcEA) | Psych2Go | 7,116,723 |
| [Neo QLED 8K: Ingenious ways to elevate your home / Samsung](https://archive.org/details/youtube-MjW440ZR5bo) | Samsung | 214,772 |
| [8 Things That Make You Attractive](https://archive.org/details/youtube-N7prTneyUXw) | Psych2Go | 2,948,749 |
| [Why you should (almost) always brine your chicken](https://archive.org/details/youtube-RxBoYsGwm2g) | The Regular Chef | 246,304 |
| [I Built LilyPichu a PC](https://archive.org/details/youtube-VE4Ruz_JEf0) | KristoferYee | 1,226,335 |
| [10 Signs Your Crush Likes You](https://archive.org/details/youtube-VJFimZterSg) | Psych2Go | 4,552,318 |
| [Coffee makers: How baseball put them in our homes](https://archive.org/details/youtube-XRCu8v9V8EY) | engineerguy | 402,109 |
| [This anime BEGINNER combo is INSANE! Full breakdown](https://archive.org/details/youtube-XplBTTxkOaw) | Pen Stock | 533,501 |
| [Amla vs. Drugs for Cholesterol, Inflammation, and Blood-Thinning](https://archive.org/details/youtube-_QfhK6R14C4) | NutritionFacts.org | 178,353 |
| [The Most Epic Patty Melt You'll Ever Taste](https://archive.org/details/youtube-_hqCFec-iSg) | Smokin' & Grillin with AB | 433,757 |
| [Creality Ender-5 Plus 3D Printer- Unboxing and Review](https://archive.org/details/youtube-coIgR2u9XrQ) | Naomi 'SexyCyborg' Wu | 1,856,033 |
| [Kodak: How George Eastman revolutionized photography](https://archive.org/details/youtube-cv2tOE4ioCI) | engineerguy | 229,735 |
| [The Secret Ingredient That Makes This Chili Hot Dog Irresistible](https://archive.org/details/youtube-o4RjDmQFDeY) | Smokin' & Grillin with AB | 234,635 |
| [PlayStation 5 Console Killer - $500 Gaming PC](https://archive.org/details/youtube-z3tJjb0g_hw) | KristoferYee | 1,094,480 |

## Held-out cases

`apple/Packages/EaseaCore/Benchmark/holdout/` is built the same way from the first 150 seconds of these
CC BY 3.0 videos (Internet Archive mirrors). They were not inspected while tuning the editor, so their
score is the unbiased one.

| Case prefix | Video | Creator |
|---|---|---|
| regularchef_brine | [Why you should (almost) always brine your chicken](https://archive.org/details/youtube-RxBoYsGwm2g) | The Regular Chef |
| engineerguy_coffee | [Coffee makers: How baseball put them in our homes](https://archive.org/details/youtube-XRCu8v9V8EY) | engineerguy |
| smokingrilling_pattymelt | [The Most Epic Patty Melt You'll Ever Taste](https://archive.org/details/youtube-_hqCFec-iSg) | Smokin' & Grillin with AB |
| milesahead_alliances | [I Tested All 3 Airline Alliances. Only One Is Worth It](https://archive.org/details/youtube-6qu5hUosBAY) | MilesAhead |

## Dev cases

`apple/Packages/EaseaCore/Benchmark/dev/` is the set used to diagnose misses while improving the editor
(the held-out set stays uninspected). Built the same way from these CC BY 3.0 videos:

| Case prefix | Video | Creator |
|---|---|---|
| naomiwu_ender5 | [Creality Ender-5 Plus 3D Printer: Unboxing and Review](https://archive.org/details/youtube-coIgR2u9XrQ) | Naomi 'SexyCyborg' Wu |
| kristoferyee_pcbuild | [I Built LilyPichu a PC](https://archive.org/details/youtube-VE4Ruz_JEf0) | KristoferYee |
| engineerguy_kodak | [Kodak: How George Eastman revolutionized photography](https://archive.org/details/youtube-cv2tOE4ioCI) | engineerguy |
| nutritionfacts_amla | [Amla vs. Drugs for Cholesterol, Inflammation, and Blood-Thinning](https://archive.org/details/youtube-_QfhK6R14C4) | NutritionFacts.org |
