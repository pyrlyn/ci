module: "github.com/pyrlyn/ci@v0"
language: version: "v0.18.0"
// Publish only files committed to Git (cue mod publish reads the tree at the tag).
source: kind: "git"
deps: "cue.dev/x/githubactions@v0": {
	v:       "v0.12.0"
	default: true
}
