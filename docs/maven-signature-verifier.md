---
title: Maven signature verifier
tags:
  - ci
  - module
---

# Maven signature verifier

The reusable [Python module](../scripts/maven_verifier/) implements the offline
cryptographic boundary for separately reviewed Maven payloads and signatures.
This is an extraction from user-authorized Tessera source candidate
`70877b216e99a6b36a18b81680042b9eac247aad`, not a new cryptographic
implementation or a dependency on that unmerged branch. Use this shared
implementation rather than copying product-specific verifiers. GnuPG is the existing
cryptographic runtime behind the narrow project-owned interface; no external Python
package, provider account, network service, publishing action or private-key handling is
introduced. Maven coordinates, exact source/deployment/run receipts, downloads,
Gradle tasks, signature-to-artifact set validation and public release decisions
remain in the consuming repository's own adapter.

## Contract

Consumers pin the exact **reviewed merged** CI source commit and verify the module,
public key snapshot and package entrypoint SHA-256 values independently before
loading code. Fetch only the immutable reviewed commit in a credential-free
step, verify the actual checkout and file hashes, and do not consume an
unmerged branch, mutable tag, or `main` ref at runtime. No source fetch or code
substitution occurs in a credentialed stage step. A consuming repository owns
its pin and its review/CI; this is a source module, not a separately published
package or shared release workflow.

The owner explicitly confirmed the Maven primary fingerprint
`B461C53B2733E2F53EC8880852A03103496D3264` on 2027-01-02. The
[immutable public snapshot](../scripts/maven_verifier/maven-signing-key.asc) is
from the owner's [official GitHub public key endpoint](https://github.com/listepo.gpg);
SHA-256 `0b2ff05c922ffbddabf96522098f43731827383ac88370f42edeb1877127766b`.
It is a single Ed25519 primary signing/certification key with no subkeys or
expiry in the reviewed snapshot. This is public material only, not a private
key or evidence that any provider secret contains this signing key.
The exact bytes are preserved by the checkout attributes on all platforms.
An offline snapshot cannot discover a later unpublished revocation or key
rotation; a changed key or signer needs independently reviewed policy and
artifact evidence.

The module provides a project-owned `KeyPolicy`, `MAVEN_OWNER_KEY`,
`PinnedGpg`, `digest`, `validate_evidence` and `VerificationError`. The caller supplies a fresh,
empty, private temporary GnuPG home. Only the reviewed public-key bytes are
copied to that home, validated, and dearmored into an isolated keyring. No
ambient keyring, configuration, agent/network discovery, keyserver, automatic
key import/retrieval or credential is used. The current policy intentionally
supports only a reviewed Ed25519 primary key, no unapproved subkeys/secret key
packets, and a single binary-document version-4 detached signature using
SHA-256, SHA-384 or SHA-512. Revoked, expired, unexpected or wrong signer/status,
noncanonical/multiple armor, and missing or changed bytes fail closed.

```python
from pathlib import Path
from tempfile import TemporaryDirectory
from maven_verifier import MAVEN_OWNER_KEY, PinnedGpg

# Obtain both expected hashes from the independently reviewed signed-artifact
# manifest, never from the consumer cache or an untrusted signature claim.
with TemporaryDirectory() as home:
    verifier = PinnedGpg(Path(home), MAVEN_OWNER_KEY)
    evidence = verifier.verify(
        payload_path,
        detached_signature_path,
        expected_payload_sha256=reviewed_payload_hash,
        expected_signature_sha256=reviewed_signature_hash,
    )
```

Both inputs must be regular non-symlink files, bounded, and byte-exact against
the caller's expected SHA-256. The helper opens checked regular descriptors
(no-follow where supported), copies and hashes at most the payload/signature
limits into a fresh private per-verification directory under the isolated GPG
home, and checks those exact copied bytes. Armor, packet and signature
verification read only these private snapshots, not the mutable source paths.
The snapshot hashes are rechecked and the directory is cleaned after verification.
Original source paths are rechecked too as a non-atomic later-use check; this
does not guarantee their bytes stay unchanged for subsequent consumers. The returned
evidence contains only the payload/signature SHA-256, exact primary/signer
fingerprints, hash algorithm, class and signature timestamps, not raw signature,
payload or GnuPG output. The consumer must constrain paths to its trusted
artifact root, reject unsafe parents/extra artifacts, and bind evidence to the
exact independently verified manifest, producer source and workflow run/attempt.
The shared `validate_evidence` checks transported receipt fields and hash/policy
bindings, not cryptography; it cannot establish authenticity for a fabricated receipt.
This helper does not establish source-to-binary provenance, provider
VALIDATED state, public publication authorization or an atomic lock against
other modifications.

## Verification

`mise run check` runs offline contract tests, including inspection of the
actual pinned public key. The central ordinary CI check also runs the actual
disposable GnuPG Ed25519 roundtrip: expected signature accepted, wrong signer,
changed payload, and multiple signatures rejected. A deterministic offline regression swaps and
restores original paths between precheck and mocked GPG reads, requires the
verified snapshot bytes to remain unchanged, and checks bounded growth rejection
and cleanup. The real roundtrip uses only temporary
synthetic keys and does not access production signing material or stage a
deployment. If that real test is unavailable, CI is not green; parser tests and
public-key inspection are not positive cryptographic signature proof.
