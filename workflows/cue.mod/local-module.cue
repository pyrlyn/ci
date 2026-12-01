// This repository's own workflows use the steps package from the working tree, so a change
// to a shared fragment is checked by the workflows in the same pull request.
// Keep it in sync with `cue mod tidy --local-only` (module.cue names v0.1.0, which the replace overrides).
deps: {
	"cue.dev/x/githubactions@v0": {}
	"github.com/pyrlyn/ci@v0": replaceWith: ".."
}
