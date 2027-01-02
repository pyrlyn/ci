---
title: Remaining work
tags:
  - ci
  - reference
---

# Remaining work

State as of 2026-12-31: the module and its reusable workflows are in use by most pyrlyn
projects, and CI on `main` is green. There is no tagged release yet; projects pin a commit in
`ci/cue/revision`. Moving the remaining repositories to this shared CI is in progress.

## P1: affects every project

- [ ] **Move `#Revision` past the fail-closed fix.** Projects should report a run as failed when
  a job result is unknown. `#Revision` still names 6ef9d2e, which is older than the fix 959b6f3,
  so projects run the earlier `ci-report.yml`. Done when `#Revision` is a `main` commit that
  contains the fix, every project is regenerated with `bash ci/cue/gen.sh update`, and each
  `ci/cue/revision` names a commit of `main`.
  Source: [`pipeline/pipeline.cue`](../pipeline/pipeline.cue),
  [[2026-12-27-review-notes#Projects still call the reporter from before the fail-closed fix]].

## P2: planned scope

- [ ] **Remove or report workflows that left the CUE.** A workflow deleted from the CUE should
  not keep running. Done when `gen` deletes and `check` reports generated files that are no
  longer in `workflows`.
  Source: [[2026-12-27-review-notes#Removed workflows stay behind]].
- [ ] **Make `/ci` report on the commit it runs.** Done when a push between the command and the
  dispatch leaves no pending status behind.
  Source: [`ci-command.yml`](../.github/workflows/ci-command.yml), [[2026-12-27-review-notes]].
- [ ] **Publish the first tagged module release.** Done when a tag is pushed, `publish.yml` has
  succeeded, the package is public and one project resolves it.
  Source: [[Build]], [[Architecture]].
- [ ] **Bring the website preview pilot online.** Done when the acceptance steps pass on one
  repository; the broker needs a maintainer's review and credentials first.
  Source: [[website-preview#Before enabling the pilot]].

## P3: polish

- [ ] **Refresh the reference pages.** Done when [[Modules]] and [[Overview]] cover the website,
  static deployment and preview workflows, and the README names the current default mise version.
  Source: [`steps/mise.cue`](../steps/mise.cue), [README](../README.md).
- [ ] **Settle the two script remarks.** Done when the no-op expression in
  `annotate-action-pins.py` is gone and `test_generate_project.py` is skipped without cue.
  Source: [[2026-12-27-review-notes]].
- [ ] **Decide on the planned `matrix` and `jobs` packages.** Done when they exist and one
  project uses them, or the README no longer plans them. Source: [[Overview]].

## In progress

- [#8](https://github.com/pyrlyn/ci/pull/8): adds a SonarQube job to this repository's own CI;
  needs a decision to finish or close it.
