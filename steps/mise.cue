// Package steps holds reusable GitHub Actions step fragments for pyrlyn projects.
package steps

// Pinned version of jdx/mise-action shared by every project.
#MiseActionRef: "jdx/mise-action@v5.2.4"

// #MiseInstall installs every tool pinned in the project's mise.toml.
// Projects may narrow `with` (for example to disable the cache) but keep the action ref.
#MiseInstall: {
	name: *"Install tools with mise" | string
	uses: #MiseActionRef
	with: {
		install: *true | bool
		cache:   *true | bool
	}
}
