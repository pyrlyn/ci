package steps

// #Pin is a third-party action pinned to a commit SHA. tag records the release the SHA
// points at, so a bump changes one place. cue-gen.sh (and consumer generators that use the
// same helper) write the generated YAML as `uses: <repo>@<sha> # <tag>` so Renovate and
// reviewers can see the version. The `uses` value itself stays `<repo>@<sha>`: putting the
// comment in the CUE string would make `cue export --out yaml` quote it, which GitHub
// Actions would treat as part of the ref.
#Pin: {
	repo: string
	sha:  =~"^[0-9a-f]{40}$"
	tag:  string
	ref:  "\(repo)@\(sha)"
}

// #Actions holds the action pins shared by every pyrlyn project.
#Actions: [string]: #Pin
#Actions: {
	checkout: {repo: "actions/checkout", sha: "3d3c42e5aac5ba805825da76410c181273ba90b1", tag: "v7.0.1"}
	cache:    {repo: "actions/cache", sha: "55cc8345863c7cc4c66a329aec7e433d2d1c52a9", tag: "v6.1.0"}
	mise:     {repo: "jdx/mise-action", sha: "3277a0f272901982804abc53abd93520db809be4", tag: "v5.4.0"}
}

// Inputs of a `uses:` step.
#With: [string]: string | number | bool
