"""Real GnuPG positive/negative test using disposable synthetic keys only.

Run in ordinary credential-free Linux CI; no production or user key is read.
The verifier gets a separate explicit synthetic public-key policy.
"""
import pathlib
import shutil
import subprocess
import tempfile

import pinned_gpg as signatures


def run(command, env, *args):
    result = subprocess.run([*command, *args], env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, timeout=60, check=False)
    if result.returncode:
        raise RuntimeError("Disposable synthetic GPG operation failed.")
    return result.stdout


def main():
    with tempfile.TemporaryDirectory(prefix="tspg-") as scratch:
        root = pathlib.Path(scratch)
        signer_home = root / "signer"
        signer_home.mkdir(mode=0o700)
        executable = shutil.which("gpg")
        if not executable:
            raise RuntimeError("GnuPG required for actual signature test.")
        command = [executable, "--no-options", "--batch", "--no-tty", "--homedir", str(signer_home),
                   "--pinentry-mode", "loopback", "--passphrase", ""]
        env = signatures.gpg_env(signer_home)
        try:
            first = "Pyrlyn CI disposable verification fixture"
            second = "Pyrlyn CI disposable wrong signer fixture"
            for uid in (first, second):
                run(command, env, "--quick-generate-key", uid, "ed25519", "sign", "1d")
            listing = run(command, env, "--with-colons", "--with-fingerprint", "--list-keys", first).decode()
            records = [line.split(":") for line in listing.splitlines()]
            fpr, = [r[9] for r in records if r[0] == "fpr"]
            created, = [int(r[5]) for r in records if r[0] == "pub"]
            key = root / "fixture-public.asc"
            key.write_bytes(run(command, env, "--armor", "--export", fpr))
            payload = root / "payload"
            payload.write_bytes(b"synthetic detached signature fixture\n")
            good, wrong = root / "good.asc", root / "wrong.asc"
            for uid, path in ((first, good), (second, wrong)):
                run(command, env, "--armor", "--digest-algo", "SHA256", "--local-user", uid,
                    "--output", str(path), "--detach-sign", str(payload))
            policy = signatures.KeyPolicy(key, fpr, signatures.digest(key), created)
            verifier = root / "verify"
            verifier.mkdir(mode=0o700)
            gpg = signatures.PinnedGpg(verifier, policy)
            exact_payload = signatures.digest(payload)
            good_hash, wrong_hash = signatures.digest(good), signatures.digest(wrong)
            result = gpg.verify(payload, good, expected_payload_sha256=exact_payload,
                                expected_signature_sha256=good_hash)
            if (result["signer_fingerprint"] != fpr or result["payload_sha256"] != exact_payload or
                result["signature_sha256"] != good_hash):
                raise RuntimeError("Actual disposable signature identity mismatch.")
            try:
                gpg.verify(payload, wrong, expected_payload_sha256=exact_payload,
                           expected_signature_sha256=wrong_hash)
            except signatures.VerificationError:
                pass
            else:
                raise RuntimeError("Wrong disposable signing key was accepted.")
            payload.write_bytes(b"tampered synthetic payload\n")
            for expected in (exact_payload, signatures.digest(payload)):
                try:
                    gpg.verify(payload, good, expected_payload_sha256=expected, expected_signature_sha256=good_hash)
                except signatures.VerificationError:
                    pass
                else:
                    raise RuntimeError("Tampered disposable payload was accepted.")
            duplicate = root / "duplicate.asc"
            duplicate.write_bytes(good.read_bytes() * 2)
            try:
                gpg.verify(payload, duplicate, expected_payload_sha256=signatures.digest(payload),
                           expected_signature_sha256=signatures.digest(duplicate))
            except signatures.VerificationError:
                pass
            else:
                raise RuntimeError("Multiple detached signatures were accepted.")
            print("Real disposable GnuPG signature accepted; wrong signer, tampered payload and duplicate signature rejected.")
        finally:
            # Only the agent created in this disposable test home, never a user's
            # ambient keyring or signing agent.
            gpgconf = shutil.which("gpgconf")
            if gpgconf:
                subprocess.run([gpgconf, "--homedir", str(signer_home), "--kill", "gpg-agent"],
                               env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                               timeout=20, check=False)


if __name__ == "__main__":
    main()
