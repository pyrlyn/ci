package steps

// #Checkout checks out a repository: the current one by default, another one with
// `with: {repository: ..., ref: ..., path: ...}`.
#Checkout: {
	name?: string
	uses:  #Actions.checkout.ref
	with?: #With
}
