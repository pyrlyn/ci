// Package steps holds reusable GitHub Actions step fragments for pyrlyn projects.
// Every fragment pins its action to a commit SHA (see #Actions) and sets nothing else,
// so the generated YAML is just `uses: <action>@<sha>` unless a project adds fields.
package steps

// Pinned jdx/mise-action shared by every project.
#MiseActionRef: #Actions.mise.ref

// #MiseInstall installs every tool pinned in the project's mise.toml. mise-action installs
// and caches by default; a project may still set `name` or `with` (for example cache: false).
#MiseInstall: {
	name?: string
	uses:  #MiseActionRef
	with?: #With & {
		install?: bool
		cache?:   bool
	}
}
