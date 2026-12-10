# Tests

`smoke.py` places a Donix order end to end (customer → restaurant → courier, 18 checks) against a stand-in database
in the browser. It reuses the Sushi Xan test harness: check out toxirovteacher/sushi-xan next to this repo
(branch `three-bots`, folder `tests/`) or point `SX_TESTS` at that folder. The logins are test-only values.
Run: `SX_FONTS=<@fontsource folder> python3 tests/smoke.py`.
