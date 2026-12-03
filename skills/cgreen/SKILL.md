---
name: cgreen
description: Loop on my PRs until every check is green and every bot review thread is fixed, pushed and resolved. Never replies and never merges
disable-model-invocation: true
argument-hint: "[ready] [PR URLs or numbers, defaults to the current branch's PR and its stack]"
---

## Instructions

Get a set of PRs green and keep going until the bots go quiet: fix failing checks, fix what the review bots flag, push, resolve the bot threads and repeat.

Invoking this skill is Charles's explicit go-ahead to commit and push fixes to these PRs until the loop ends. It covers nothing else.

### Hard limits

- **Never speak as Charles.** No comments, replies, reviews, reactions or edits to PR titles and descriptions. The only writes to GitHub are pushing commits, resolving bot threads and re-running failed jobs.
- **Never merge.** No merge, auto-merge or merge queue. Never close a PR.
- **Leave human threads alone.** Don't fix, resolve or answer them. They go in the final report.
- **Never cheat a check green.** No skipped or deleted tests, weakened assertions, ignore directives or loosened lint config. If that is the only way to pass, stop and report it.
- **Drafts stay drafts** unless `$ARGUMENTS` contains `ready`.

### Step 1: Pick the PRs

- **PR URLs or numbers in `$ARGUMENTS`:** those PRs. They can span repos.
- **A description in `$ARGUMENTS`** (for example "all PRs from this session"): work out the list from the conversation, state it in one line and carry on.
- **Nothing given:** the current branch's PR. If the branch is part of a stack (`gh stack view --json`), every open PR in that stack.

If `ready` was passed, run `gh pr ready` on each draft now.

### Step 2: Start the loop

Invoke the `loop` skill with no interval so it paces itself. Give it this prompt with the PRs filled in:

```
Follow the "Each round" section of ~/.claude/skills/cgreen/SKILL.md for these PRs: <PR URLs>. Re-read that file if it is no longer in context. Never reply to comments. Never merge.
```

Use this command as the loop's Monitor. It prints only when something changes (a check fails, a bot opens a thread, a head moves) and exits once no check is pending, so the wakeup delay is just a fallback of 1200 seconds or more.

```bash
~/.claude/skills/cgreen/state.sh --watch <PR URLs>
```

### Each round

**1. Read the state.**

```bash
~/.claude/skills/cgreen/state.sh <PR URLs>
```

For each PR this prints the head SHA, mergeability, check counts, every failing check with its link, every unresolved bot thread with its id and the latest top-level comment and review from each bot. A bot is any author GitHub types as `Bot`. Drop PRs that are merged or closed.

**2. Work out what is real.**

- **Failing checks.** Read the failing log before touching code: `gh run view <run id> --repo <owner/repo> --log-failed`, with the run id taken from the check link. Use the repo's CI debugging skill if it has one. If this PR caused the failure, fix it. If it didn't (also red on the base branch, an infra error, a timeout, a known flake), run `gh run rerun <run id> --repo <owner/repo> --failed` once. If it fails the same way again, stop re-running it and put it in the report.
- **Bot threads.** Bots are often wrong, so check each claim against the code before changing anything. Valid: fix it properly. Not valid or not worth doing: change nothing and dismiss it with evidence.
- **Dismissals need evidence.** Dismissing a bot finding or writing off a failing check as not ours is a claim, so prove it with something Charles can check: the `file:line` that already handles the case, a command or test you ran with its output or a link to the same failure on the base branch. "Looks fine", "unlikely" and "out of scope" are not evidence. If you can't produce any, it isn't dismissed: fix it.
- **Top-level bot comments and reviews** can carry findings too. Judge them the same way. There is nothing to resolve on those.
- **Conflicts.** If `mergeable` is `CONFLICTING`, rebase onto the base branch. In a stack use `gh stack rebase`.

**3. Fix and verify locally.**

- Work on the PR's own branch. If it isn't checked out here, use a separate worktree instead of switching away from uncommitted work.
- In a stack, fix in the layer that owns the code then restack the layers above it.
- When the failing check can run locally, reproduce it and confirm the fix before pushing. A CI round costs 20 minutes or more.

**4. Commit and push once per PR.** Every push re-triggers CI and the review bots, so batch the whole round into one push. One commit per logical fix, following the global commit rules. Push with `git push` (`gh stack push` for a stack). Force only with `--force-with-lease` and only after a rebase.

**5. Resolve the bot threads** you handled once the push is on GitHub. That includes the ones you dismissed with evidence. Never reply.

```bash
gh api graphql -f query='mutation($id: ID!) { resolveReviewThread(input: {threadId: $id}) { thread { isResolved } } }' -f id=<thread id>
```

**6. Wait** for the watch to report. Bots re-review after a push, so expect new threads.

### Done when

On the current head SHA of every PR: no check failing or pending and no unresolved bot thread. Confirm with one last `state.sh` run then end the loop.

Park a PR and keep going on the rest when:

- the same check has failed after three different fixes
- a check needs something only Charles can do: a secret, a permission, a product call or an approval gate such as visual review snapshots

### Report

One line per PR: link, final state and what you fixed. Then only the sections that apply:

- bot findings you dismissed with the evidence for each. There is no reply on the thread, so this is the only record.
- checks you re-ran as flakes or that are still red, with the evidence
- parked PRs and what each one needs from Charles
- open human threads, linked
