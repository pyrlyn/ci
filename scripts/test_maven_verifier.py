"""Offline parser/identity negatives and actual pinned public-key inspection.

Synthetic status/receipt data exercises rejection only; it does not prove
a cryptographic signature. Real ephemeral GPG roundtrip is a separate CI test.
"""
import pathlib
import os
import tempfile
import unittest
from unittest.mock import patch

from maven_verifier import pinned_gpg as signatures

POLICY = signatures.MAVEN_OWNER_KEY

NOW = POLICY.created + 100


def status(fingerprint=POLICY.fingerprint, primary=POLICY.fingerprint,
           hash_algorithm="8", sigclass="00", created=POLICY.created, expires=0):
    return ("[GNUPG:] NEWSIG\n"
            f"[GNUPG:] KEY_CONSIDERED {fingerprint} 0\n"
            f"[GNUPG:] GOODSIG {fingerprint[-16:]} fixture\n"
            f"[GNUPG:] VALIDSIG {fingerprint} 2026-12-16 {created} {expires} 4 0 22 {hash_algorithm} {sigclass} {primary}\n")


class SignatureTests(unittest.TestCase):
    def test_policy_requires_exact_full_fingerprint_digest_and_timestamp(self):
        for changes in ({"fingerprint": "aaa"}, {"sha256": "a" * 63}, {"created": 0}):
            fields = {"key": POLICY.key, "fingerprint": POLICY.fingerprint, "sha256": POLICY.sha256,
                      "created": POLICY.created, **changes}
            with self.assertRaises(signatures.VerificationError):
                signatures.KeyPolicy(**fields)

    def test_actual_confirmed_public_key_inspection(self):
        with tempfile.TemporaryDirectory(prefix="tessera-pgp-test-") as home:
            signatures.PinnedGpg(pathlib.Path(home), POLICY)

    def test_wrong_key_digest_rejected_before_gpg(self):
        with tempfile.TemporaryDirectory(prefix="ci-pgp-key-") as home:
            policy = signatures.KeyPolicy(POLICY.key, POLICY.fingerprint, "0" * 64, POLICY.created)
            with self.assertRaises(signatures.VerificationError):
                signatures.PinnedGpg(pathlib.Path(home), policy)

    def test_expected_digest_and_regular_input_required_before_verify(self):
        with tempfile.TemporaryDirectory(prefix="ci-pgp-input-") as directory:
            root = pathlib.Path(directory)
            home = root / "home"
            home.mkdir(mode=0o700)
            verifier = signatures.PinnedGpg(home, POLICY)
            payload = root / "payload"
            payload.write_bytes(b"synthetic")
            signature = root / "signature.asc"
            signature.write_bytes(b"synthetic, not a cryptographic signature")
            for expected_payload, expected_sig in (("0" * 64, signatures.digest(signature)),
                                                    (signatures.digest(payload), "0" * 64)):
                with self.assertRaisesRegex(signatures.VerificationError, "digest/size/type"):
                    verifier.verify(payload, signature, expected_payload_sha256=expected_payload,
                                    expected_signature_sha256=expected_sig)
            with self.assertRaisesRegex(signatures.VerificationError, "unsafe"):
                verifier.verify(root / "home" / ".." / "payload", signature,
                                expected_payload_sha256=signatures.digest(payload),
                                expected_signature_sha256=signatures.digest(signature))
            alias = root / "alias"
            alias.symlink_to(payload)
            with self.assertRaisesRegex(signatures.VerificationError, "digest/size/type"):
                verifier.verify(alias, signature, expected_payload_sha256=signatures.digest(payload),
                                expected_signature_sha256=signatures.digest(signature))

    def test_verification_reads_checked_snapshots_even_if_originals_swap_and_revert(self):
        # A deterministic TOCTOU adversary: the original bytes change after
        # precheck and are restored after the mocked GPG read. The old
        # original-path verifier saw the replacement but reported old hashes.
        with tempfile.TemporaryDirectory(prefix="ci-pgp-race-") as directory:
            root = pathlib.Path(directory)
            home = root / "home"
            home.mkdir(mode=0o700)
            verifier = signatures.PinnedGpg(home, POLICY, now=NOW)
            payload, asc = root / "payload", root / "signature.asc"
            source_bytes = b"reviewed payload"
            signature_bytes = b"-----BEGIN PGP SIGNATURE-----\n\nZml4dHVyZQ==\n-----END PGP SIGNATURE-----\n"
            payload.write_bytes(source_bytes)
            asc.write_bytes(signature_bytes)
            expected_payload, expected_asc = signatures.digest(payload), signatures.digest(asc)
            observed = []

            def swap_on_packet_check(path):
                payload.write_bytes(b"substitution payload")
                asc.write_bytes(b"substitution signature")
                # This synthetic adapter records bytes presented to the GPG
                # read, then restores original files before postcheck.
                observed.append((path, path.read_bytes()))
                return ["signature packet"]

            def read_and_restore(*args):
                sig_path, payload_path = pathlib.Path(args[-2]), pathlib.Path(args[-1])
                observed.extend(((sig_path, sig_path.read_bytes()), (payload_path, payload_path.read_bytes())))
                payload.write_bytes(source_bytes)
                asc.write_bytes(signature_bytes)
                return status()

            with patch.object(verifier, "packet_types", side_effect=swap_on_packet_check), \
                    patch.object(verifier, "run", side_effect=read_and_restore):
                evidence = verifier.verify(payload, asc, expected_payload_sha256=expected_payload,
                                           expected_signature_sha256=expected_asc)
            self.assertEqual([value for _, value in observed], [signature_bytes, signature_bytes, source_bytes])
            for path, _ in observed:
                self.assertNotIn(path, {payload, asc})
                self.assertEqual(path.parent.parent, home)
                self.assertFalse(path.parent.exists(), "private signature snapshots must be cleaned")
            self.assertEqual(evidence["payload_sha256"], expected_payload)
            self.assertEqual(evidence["signature_sha256"], expected_asc)
            self.assertEqual(payload.read_bytes(), source_bytes)
            self.assertEqual(asc.read_bytes(), signature_bytes)

    def test_growth_after_fstat_is_bounded_and_rejected(self):
        with tempfile.TemporaryDirectory(prefix="ci-pgp-growth-") as directory:
            root = pathlib.Path(directory)
            source = root / "source"
            source.write_bytes(b"1234")
            original_read = os.read
            changed = False

            def grow_after_first_read(fd, count):
                nonlocal changed
                data = original_read(fd, count)
                if not changed:
                    changed = True
                    with source.open("ab") as stream:
                        stream.write(b"5")
                return data

            with patch.object(signatures.os, "read", side_effect=grow_after_first_read), \
                    self.assertRaisesRegex(signatures.VerificationError, "digest/size/type"):
                signatures.bounded_digest(source, 4, root / "copy")
            self.assertTrue(changed)

    def test_status_exact_pinned_signer(self):
        result = signatures.parse_status(status(), NOW, POLICY)
        self.assertEqual(result["signer_fingerprint"], POLICY.fingerprint)
        self.assertEqual(result["primary_fingerprint"], POLICY.fingerprint)

    def test_wrong_signer_primary_algorithm_time_class(self):
        for kwargs in ({"fingerprint": "0" * 40}, {"primary": "0" * 40},
                       {"hash_algorithm": "2"}, {"sigclass": "01"},
                       {"created": POLICY.created - 1}, {"created": NOW + 1},
                       {"expires": NOW}, {"created": "not-a-time"}, {"expires": "-1"}):
            with self.subTest(kwargs=kwargs), self.assertRaises(signatures.VerificationError):
                signatures.parse_status(status(**kwargs), NOW, POLICY)

    def test_nonvalid_duplicate_or_extra_status(self):
        for value in (status() + status(), status() + "[GNUPG:] BADSIG wrong\n",
                      status() + "[GNUPG:] EXPKEYSIG wrong\n", status() + "[GNUPG:] REVKEYSIG wrong\n",
                      status() + "[GNUPG:] ERRSIG wrong\n", status() + "[GNUPG:] NO_PUBKEY wrong\n",
                      status() + "[GNUPG:] EXPSIG wrong\n", status() + "raw output\n",
                      status().replace("[GNUPG:] NEWSIG\n", "")):
            with self.assertRaises(signatures.VerificationError):
                signatures.parse_status(value, NOW, POLICY)

    def test_transported_evidence_cannot_change_signer_digest_or_policy(self):
        evidence = {"payload_sha256": "a" * 64, "signature_sha256": "b" * 64,
                    **signatures.parse_status(status(), NOW, POLICY)}
        signatures.validate_evidence(evidence, POLICY, expected_payload_sha256="a" * 64,
                                     expected_signature_sha256="b" * 64, now=NOW)
        for key, value in (("signer_fingerprint", "0" * 40), ("primary_fingerprint", "0" * 40),
                           ("payload_sha256", "c" * 64), ("signature_sha256", "c" * 64),
                           ("hash_algorithm", "2"), ("hash_algorithm", []), ("signature_class", "01"),
                           ("expires", NOW), ("created", NOW + 1), ("raw", "not allowed")):
            with self.subTest(key=key), self.assertRaises(signatures.VerificationError):
                signatures.validate_evidence({**evidence, key: value}, POLICY,
                                             expected_payload_sha256="a" * 64,
                                             expected_signature_sha256="b" * 64, now=NOW)

    def test_strict_single_detached_armor(self):
        sample = b"-----BEGIN PGP SIGNATURE-----\n\nZml4dHVyZQ==\n-----END PGP SIGNATURE-----\n"
        signatures.check_signature_armor(sample)
        for data in (sample * 2, b"prefix\n" + sample, sample + b"trailing\n",
                     sample + b"\n", sample.replace(b"Zml4", b"\x00Zml4"), sample.replace(b"Zml4", b"\xffZml4")):
            with self.assertRaises(signatures.VerificationError):
                signatures.check_signature_armor(data)


if __name__ == "__main__":
    unittest.main()
