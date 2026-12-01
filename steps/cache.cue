package steps

// #Cache caches a path between runs. path and key are project-specific.
#Cache: {
	name?: string
	uses:  #Actions.cache.ref
	with: #With & {
		path:            string
		key:             string
		"restore-keys"?: string
	}
}
