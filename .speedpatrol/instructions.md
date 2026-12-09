# About the app

Shortest Path Forever is a World of Warcraft: Forever addon written in Lua 5.1. The game cannot run
here, so what is measured is the planner under its own offline benches, which stub the client API and
load the addon files the TOC lists, in order.

Three benchmarks:

- `planner.journey` runs `luajit -joff tests/journey_bench.lua`. The script plans four journeys and
  fails unless each settles into one committed route; it prints the worst frame but asserts no budget.
- `planner.client` (`kind: custom`) runs the same bench over the in-game comparison's routes
  (`tests/journey_bench.lua . ingame`) and reports `client_shaped_ms`, the seconds the client takes to
  the shaped walk: the bench simulates the client's frame (the rest of the game's frame time, and the
  client's slower Lua) so the planner's frame allowance and slicing play out as in game.
- `planner.hearth` runs `luajit -joff tests/hearth_savings_bench.lua`, the hearthstone savings
  comparison. Its strict 3 ms budget is a local machine budget (AGENTS.md says so), which is why this
  benchmark runs it without `SPF_BENCH_STRICT`.

Wall time here includes luajit's own startup, roughly 20 ms, so a change under about 10 percent of the
numbers will not be visible. Anything worth keeping also has to pass the repo's gate: `stylua --check .`,
`luacheck .`, `tools/typecheck.sh` and every spec, with lua-language-server 3.19.1 and stylua 2.5.2,
which are the CI pins rather than whatever this machine has installed.


## On pull requests

`.github/workflows/speedpatrol.yml` runs `speedpatrol compare` on every pull request: three A/B rounds
against the base branch over `planner.journey` and `planner.hearth`, failing the job on a regression, and
three A/B rounds over `planner.client` against this branch's previous head, which only reports and still runs
when the main comparison fails: main has no `ingame` mode to compare it with, and the slices are judged by hand.
That table is in the job summary, where it does not replace the pull request's comment. CI's `check` job runs
both benches as well.

## Never do these things

- Never start the game, Battle.net, Lutris or Wine.
- Never commit a speed-up that only the benchmark likes: it has to pass the full gate.
- Never leave scratch files in the commit.
