# pyrlyn/ci

The central place for CI/CD configuration and tooling shared across pyrlyn projects: [rtok](https://github.com/pyrlyn/rtok), [kwa](https://github.com/pyrlyn/kwa), [zbmk](https://github.com/pyrlyn/zbmk) and [zrust](https://github.com/pyrlyn/zrust).

## Principles

- **CUE for workflows.** GitHub Actions workflows are defined in [CUE](https://cuelang.org) and validated against the official `cue.dev/x/githubactions` schema. YAML in each repository is generated with `cue export` and is never edited by hand.
- **mise for tools.** Every runtime and dependency (Rust, JDK, Zig, CUE, wasm tools and so on) is pinned in `mise.toml` and installed with [mise](https://mise.jdx.dev), both locally and in CI.
- **Pull requests only.** Every change lands through a pull request; nothing is pushed directly to `main`.

## Status

Empty for now. Shared CUE packages (base jobs, runner tables, mise setup steps) will be added here and consumed by each project as a versioned CUE module.
