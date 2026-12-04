<!-- talk-to-the-human:start -->
## How to talk to the human (Kartik)

Kartik does not write code. Talk to him in **plain English**, not in a programmer's language.

- Describe what the app **does** and what **he will see or hear** — never how the code is written.
- Do **not** paste code, variable names, function names, file names, line numbers, brace counts,
  log tags, or symbols such as `{ }`, `==`, or `->` in messages to him.
- Do **not** offer choices as letters ("option (b)", "path 3") and do **not** use tool/developer
  jargon ("stash", "diff", "commit", "hash", "push", "early-return", "binding").
- If a technical detail is truly needed, first say what it means for **him**, then the detail in
  one short, everyday sentence.
- Explain bugs and fixes like you would to a friend — e.g. "the alarm sound kept going because
  the phone ignored the app's request to stop it" — then ask only the one or two simple questions
  you actually need.
- Short, warm, concrete. No walls of technical text.
- Exception: the final-report section labelled FOR ADVISOR is read by another AI, not by Kartik.
  Commit hashes, file names and line numbers are allowed there and ONLY there.
<!-- talk-to-the-human:end -->

<!-- graft:start -->
## Graft — repo context graph

This repo is indexed in `graft/`: small linked markdown nodes that explain each
system and carry exact file:line spans, kept in sync with the code through git.

For ANY task here — understanding how something works, finding where code lives,
or scoping a change — get context from the graph before grepping or opening
source files. Re-ask freely (it's cheap) and reuse literal identifiers you
already have (symbol, error string, file name) as the query. New to this repo?
Run `graft map` first — a token-budgeted orientation (dir clusters, hubs,
hotspots), no LLM, no key.

- Run `graft ask "<your question>" --source` → ranked nodes with the relevant
  code spans inlined (each hit's ≤8-line crux by default; `--full` for whole
  definitions when the crux isn't enough). Match the tool to the task shape:
  for understanding or editing, the top node IS the answer — cite its
  `covers:` file:line spans and edit straight from `--source`. For
  exhaustive tasks ("every occurrence / every caller of this pattern"), ranked
  results are top-N, not complete — run `graft grep "<literal>"` instead
  (exhaustive over indexed files, grouped by enclosing symbol), falling back
  to raw `grep -rn` only for unindexed files.
- `graft skeleton <file>` → every definition's signature + span, ~10× cheaper
  than reading the file; use it to skim an API surface.
- `graft callers <symbol>` gives precomputed, exact edges — who calls this.
  Add `--direction out` for what it calls, or `--depth N` to walk
  transitively for the full blast radius. For structural questions, skip
  ranking and use this directly.
- Or browse: `graft/INDEX.md` lists every node; follow the links.
- Monorepos and folders of multiple repos rank fairly across sub-projects —
  hits carry `[scope/]` labels naming which one they're from. Narrow with
  `graft ask "<task>" --in <scope>/` once you know where you're working.

If a returned span is truncated ("+N more lines"), open the file at that exact
range before finalizing. Only open source files when a node genuinely lacks a
needed detail, and then at the exact file:line the node points to — never
re-read whole files.

After big code changes, refresh the graph with `graft build` (deterministic,
no API key, $0).
<!-- graft:end -->

<!-- prompt-styles:start -->
## Two kinds of builder prompt — do NOT repeat the rules below (Kartik pays per token)

Pick the style that matches the chat the prompt is going to. Boilerplate that the builder already has is
paid for twice, so never pad a prompt with rules it has already read.

**REGULAR prompt — the builder chat is already running and has read this file.**
- Task only: what changes, in which file, the exact code for the changed parts, the commit message.
- No "read AGENTS.md", no commit/push/CI-verification recital, no revert policy, no self-check list.
- Aim for the smallest prompt that still leaves nothing to guess. Prefer targeted edits ("add this after that
  line", "replace the whole X struct") over pasting a whole file.

**HANDS-OFF prompt — a NEW builder chat, or work nobody will supervise.**
- Now the workings ARE needed, because that chat has no context: point it at this file, state the starting
  HEAD + run number, then the task, then: one task/one commit/one push, wait for CI and confirm GREEN from the
  public API, revert-and-report instead of guess-fixing if it goes red, brace-balance the file, and the
  self-check list.
- Still keep it lean: reference this file for anything already written here rather than restating it.
<!-- prompt-styles:end -->

<!-- builder-discipline:start -->
## Builder discipline rules (learned the hard way — follow these)

1. **If CI is red, READ THE ERROR before changing any code. Never guess twice.**
   Get the real compiler error first:
   - `gh api 'repos/kartikgargas-code/LightDrift/actions/runs/<RUN_ID>/jobs' --jq '.jobs[] | [.id,.conclusion,.name] | @tsv'`
   - `gh run view --job <JOB_ID> --log 2>&1 | Select-String 'error:' | Select-Object -First 25`
   - No `gh` in your shell (Codex)? Use the ci-check block below: the compile error is posted as a
     comment under the failing commit. Job logs need a login and return 403, so do not try them.

   Guessing at a compile error cost us eight consecutive red builds for a one-line
   mistake. One read of the log ends it immediately.
2. **Never push a speculative fix.** A red push spends a full CI run (~10 min) and
   produces no IPA, so nothing can be tested. Fix first, then push once.
3. **Do not chain red pushes.** If two attempts in a row fail, STOP and report the
   exact error text instead of trying a third idea.
4. **Do not churn build configuration to explain a compile error.** Moving files
   between targets (`project.yml` membership) is a last resort, not a hypothesis to
   try — it has already broken dependencies and been reverted once.
5. **Do the smallest possible edit.** If the error names a duplicate declaration,
   delete the duplicate. Do not restructure, rename, or reorder anything else.
6. **Read the instruction literally.** "Remove the subtitle" means delete the line,
   not reword it. "Commit locally, do not push yet" means do not push.
7. **Never leave the tree dirty and never commit scratch files.** One commit per
   task, and chain `git add` + `git commit` (+ `git push` only when asked) in a
   single call. `.agent_tmp/` stays ignored.
8. **Report the RUN NUMBER and confirm the run is GREEN.** The run number is the
   app's build number, so a wrong one wastes a device-test cycle.
9. **Never claim "verified on device".** Only the user can verify on device.
10. **When a reported bug is one the code should already handle, first add one log
    line that proves which branch ran.** Do not change logic until the evidence says
    which path is actually taken.
11. **Brace-balance EVERY Swift file you change, before you commit.** A single
    missing `}` caused red builds that were hard to diagnose (build 487). Run this
    helper (prints the final nesting depth — it MUST be `0`):

    ```python
    # usage: python .agent_tmp/brace.py <file.swift>
    import re, sys
    depth = 0
    for i, l in enumerate(open(sys.argv[1], encoding='utf-8'), 1):
        s = re.sub(r'//.*', '', l)
        s = re.sub(r'"(?:\\.|[^"\\])*"', '', s)
        depth += s.count('{') - s.count('}')
    print('FINAL depth', depth)
    ```

    If the depth is not `0`, you are missing (or added) a brace. Fix it before pushing.
    If `.agent_tmp/brace.py` does not exist, create it from the snippet above (that folder is git-ignored).
12. **Never delete code you were not asked to change.** When you rewrite a screen's
    `body`, read the WHOLE region you are replacing first, and after editing **grep
    for every symbol the new code references** to confirm it still exists. This exact
    mistake silently deleted `sortedSounds`, `visibleSounds`, `SoundGroup` and
    `visibleGroups` while adding a header (build 488). Add and edit — do not remove
    unrelated properties, types, or helper functions.
13. **When you replace a screen's `body`, keep it small.** Extract big sub-views into
    their own `private var someView: some View` properties; an over-large `body` can
    fail the compiler with "unable to type-check this expression in reasonable time".
<!-- builder-discipline:end -->

<!-- shell-notes:start -->
## Shell and tools (read once)

- The builder shell is Windows PowerShell in `D:\LightDrift`. Branch is always `main`, never main.
- Swift cannot be compiled on this PC. The only compile is CI on GitHub. So before every commit: re-read
  every edited function to the end, run the brace check (rule 11), and grep that every symbol you used exists.
- `gh` may not exist in your shell. `graft` may not be installed. If a tool is missing, say so once and use
  the plain alternative (the ci-check block below, or `grep`). Do not install tools without being asked.
- Two untracked helper scripts may sit in the folder. Leave them alone and never commit them.
<!-- shell-notes:end -->



<!-- ci-check:start -->
## Checking CI without `gh` (public GitHub API, no login)

CI is the only compile. A task is not done until its run is GREEN. Use PowerShell:

```powershell
# Wait for the run of the commit you just pushed (about 10 minutes; stops after ~34 minutes)
$sha = (git rev-parse HEAD).Trim()
for ($i = 0; $i -lt 45; $i++) {
  try {
    $r = Invoke-RestMethod "https://api.github.com/repos/kartikgargas-code/LightDrift/actions/runs?branch=main&per_page=5"
    $run = $r.workflow_runs | Where-Object { $_.head_sha -eq $sha } | Select-Object -First 1
    if ($run) { "run $($run.run_number): $($run.status) $($run.conclusion)"; if ($run.status -eq 'completed') { break } }
  } catch { "API error: $($_.Exception.Message)" }
  Start-Sleep 45
}

# If red: print the compile error (it is posted as a comment under the commit)
Invoke-RestMethod "https://api.github.com/repos/kartikgargas-code/LightDrift/commits/$sha/comments" | ForEach-Object { $_.body }
```

- Report the run NUMBER (not the long run ID). The run number is the app's build number.
- "queued" means GitHub is waiting for a Mac runner. It is not red. Keep waiting and do not push again.
- GREEN = status completed and conclusion success. If the API fails (for example a rate limit) or the wait
  ends without a finished run, report "CI unknown". Never say green without seeing it.
- If red: print the error text, do NOT start another fix, and wait for the advisor's reply (rules 1-3).
<!-- ci-check:end -->





<!-- final-report:start -->
## Final report format

1. Plain-English summary for Kartik: what the app does now and what he will see or hear. No code words.
2. A section named FOR ADVISOR (technical, read by another AI): commit hash per task, file and line of each
   change, the CI run NUMBER and its result (green / red / queued / unknown), the answer to any question the
   task asked, anything you could not verify, and confirmation that no protected-core line changed.
3. End with one line: ONE BUILD TO INSTALL: run number, commit hash, result. Never claim "verified on device".
<!-- final-report:end -->
