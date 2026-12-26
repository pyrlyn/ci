# AGENTS.md

If an AGENTS.md or CLAUDE.md exists higher in the tree, follow it too; on conflict, ask the creator.

## What this repo is

Shared CI configuration for pyrlyn projects. The CUE module `github.com/pyrlyn/ci@v0` provides
the `steps` package with GitHub Actions step fragments pinned by commit SHA; projects import it
and generate their workflow YAML with `cue export`. This repository's own workflows are written
in `workflows/` and generated into `.github/workflows/` with `mise run gen`; the YAML is never
edited by hand and `mise run check` fails when it is stale.

| Path | Role |
| --- | --- |
| `steps/` | Published package: action pins and step fragments. |
| `workflows/` | This repository's workflows and the reusable ones, a separate unpublished CUE module. |
| `scripts/` | Generator and the helper that adds tag comments to pinned actions. |
| `.github/workflows/` | Generated YAML. |
| `.github/actions/stop-run/` | Composite action that cancels a run from a failed job. |

## Documentation

Docs and specs are kept in Obsidian format. The repository root is the vault (`.obsidian/`);
notes live in `docs/` and start from `docs/Home.md`.

- Every note starts with YAML frontmatter: `title` and `tags` (the repository name plus the note
  type: `moc`, `overview`, `architecture`, `module`, `guide`, `reference`, `spec`, `research` or
  `adr`).
- Link notes with wiki-links (`[[Note]]`, `[[Note#Heading]]`, `[[Note|text]]`) and embed with
  `![[file]]`. Use Markdown links only for URLs and for source files and folders.
- Every new note is linked from `docs/Home.md` or from a note it links to. No orphan notes and no
  broken wiki-links.
- `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, the changelog and the plan files stay plain GitHub
  Markdown.
- A change that alters behavior a note describes updates that note in the same pull request.
