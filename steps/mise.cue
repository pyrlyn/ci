// Package steps holds reusable GitHub Actions step fragments for pyrlyn projects.
// Every fragment pins its action to a commit SHA (see #Actions). Generated YAML is
// `uses: <action>@<sha> # <tag>` (the comment is added by the generator from #Pin.tag).
package steps

// Pinned jdx/mise-action shared by every project.
#MiseActionRef: #Actions.mise.ref

// Default mise binary installed by mise-action. Keep it at or above the highest min_version in caller mise.toml files.
#DefaultMiseVersion: "2026.12.15"

// #MiseInstall installs every tool pinned in the project's mise.toml. mise-action installs
// and caches by default. `with.version` pins the mise binary itself (Renovate's
// github-actions manager updates this input). A project may still set `name` or other
// `with` fields (for example cache: false); the default version is kept unless overridden.
#MiseInstall: {
	name?: string
	uses:  #MiseActionRef
	with: #With & {
		version:  *#DefaultMiseVersion | string
		install?: bool
		cache?:   bool
	}
}
