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
	attestProvenance: {repo: "actions/attest-build-provenance", sha: "4d101475d8b20a2381f78447822ac1eab6504dd8", tag: "v4.2.2"}
	cache:            {repo: "actions/cache", sha: "55cc8345863c7cc4c66a329aec7e433d2d1c52a9", tag: "v6.1.0"}
	cacheRestore:     {repo: "actions/cache/restore", sha: "55cc8345863c7cc4c66a329aec7e433d2d1c52a9", tag: "v6.1.0"}
	cacheSave:        {repo: "actions/cache/save", sha: "55cc8345863c7cc4c66a329aec7e433d2d1c52a9", tag: "v6.1.0"}
	checkout:         {repo: "actions/checkout", sha: "3d3c42e5aac5ba805825da76410c181273ba90b1", tag: "v7.0.1"}
	codeqlAnalyze:    {repo: "github/codeql-action/analyze", sha: "24c54180a607b1449ed407dd24f251e4e9147c8d", tag: "v4.38.3"}
	codeqlInit:       {repo: "github/codeql-action/init", sha: "24c54180a607b1449ed407dd24f251e4e9147c8d", tag: "v4.38.3"}
	codeqlSarif:      {repo: "github/codeql-action/upload-sarif", sha: "24c54180a607b1449ed407dd24f251e4e9147c8d", tag: "v4.38.3"}
	downloadArtifact: {repo: "actions/download-artifact", sha: "9000827ccba6bdab643e8b6fd33ac0654aef8333", tag: "v8.0.2"}
	mise:             {repo: "jdx/mise-action", sha: "409a78585f16b1cb5a75497118d8054c35839b01", tag: "v5.6.2"}
	rustCache:        {repo: "Swatinem/rust-cache", sha: "6323deb102c322ba6fcbdcafc7e3dddab59af2b6", tag: "v2.9.2"}
	setupDotnet:      {repo: "actions/setup-dotnet", sha: "0f4a354dd5547a28c70b7853dbd95d5b67886e73", tag: "v6.1.0"}
	setupGo:          {repo: "actions/setup-go", sha: "4b73464bb391d4059bd26b0524d20df3927bd417", tag: "v6.3.0"}
	setupGradle:      {repo: "gradle/actions/setup-gradle", sha: "e8fca55a592a1b6a1217db26eec54c8faaf5aceb", tag: "v6.5.0"}
	setupJava:        {repo: "actions/setup-java", sha: "d1374f8ac74474200d16ef8ecee22c7ae7a51880", tag: "v6.3.0"}
	setupJust:        {repo: "extractions/setup-just", sha: "53165ef7e734c5c07cb06b3c8e7b647c5aa16db3", tag: "v4"}
	setupNode:        {repo: "actions/setup-node", sha: "8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce", tag: "v7.2.0"}
	setupPython:      {repo: "actions/setup-python", sha: "6d4fd22b20465ccc0f7354476588e8df7c9ca0e0", tag: "v7.1.0"}
	setupZig:         {repo: "mlugg/setup-zig", sha: "d1434d08867e3ee9daa34448df10607b98908d29", tag: "v2.2.1"}
	sonar:            {repo: "SonarSource/sonarqube-scan-action", sha: "df8fcbf68e4d0aa897a60b23717c13dec6bfe079", tag: "v9.0.0"}
	uploadArtifact:   {repo: "actions/upload-artifact", sha: "cf430e030ddbb5b0abf93d22962f4752f3646cd9", tag: "v7.0.2"}
}

// Inputs of a `uses:` step.
#With: [string]: string | number | bool
