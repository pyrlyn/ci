"""Reusable offline detached OpenPGP verifier for reviewed Maven signing keys.

Extracted from owner-approved Tessera source candidate 70877b216e99a6b36a18b81680042b9eac247aad.
No provider, workflow/repository identities, credentials, network or signing operations.
Only the reviewed Ed25519 primary-key, version-4 binary-document signature policy is supported.
"""
from dataclasses import dataclass
import hashlib
import os
import pathlib
import re
import shutil
import stat
import subprocess
import tempfile
import time


class VerificationError(Exception):
    """A verified signature contract failed; no raw provider or GPG output."""


def require(condition, message):
    if not condition:
        raise VerificationError(message)


HEX_SHA256 = re.compile(r"[0-9a-f]{64}")
MAX_PUBLIC_KEY = 64 * 1024
MAX_SIGNATURE = 64 * 1024
MAX_PAYLOAD = 64 * 1024 * 1024
HASH_ALGORITHMS = frozenset({"8", "9", "10"})  # SHA-256, SHA-384 and SHA-512
ALLOWED_STATUS = {"NEWSIG", "KEY_CONSIDERED", "SIG_ID", "GOODSIG", "VALIDSIG",
                  "TRUST_UNDEFINED", "TRUST_MARGINAL", "TRUST_FULLY", "TRUST_ULTIMATE"}


@dataclass(frozen=True)
class KeyPolicy:
    key: pathlib.Path
    fingerprint: str
    sha256: str
    created: int

    def __post_init__(self):
        require(isinstance(self.key, pathlib.Path) and
                isinstance(self.fingerprint, str) and re.fullmatch(r"[0-9A-F]{40}", self.fingerprint) and
                isinstance(self.sha256, str) and HEX_SHA256.fullmatch(self.sha256) and
                type(self.created) is int and self.created > 0, "invalid reviewed public key policy")


# Owner-confirmed Maven primary fingerprint and immutable profile-key bytes.
MAVEN_OWNER_KEY = KeyPolicy(
    pathlib.Path(__file__).with_name("maven-signing-key.asc"),
    "B461C53B2733E2F53EC8880852A03103496D3264",
    "0b2ff05c922ffbddabf96522098f43731827383ac88370f42edeb1877127766b",
    1797448475,
)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def bounded_digest(path, limit, destination=None):
    """Hash bytes from a checked regular descriptor; optionally snapshot them.

    The caller owns the artifact root and must constrain parent paths. Final
    symlinks and descriptor/initial path identity mismatches are refused before
    reading. A size-limited stream is hashed even if the file grows after fstat.
    """
    require(isinstance(path, pathlib.Path) and ".." not in path.parts,
            "unsafe detached verification input path")
    fd = None
    try:
        initial = path.lstat()
        require(stat.S_ISREG(initial.st_mode) and 0 < initial.st_size <= limit,
                "detached verification input digest/size/type mismatch")
        flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_BINARY", 0)
        fd = os.open(path, flags)
        opened = os.fstat(fd)
        current = path.lstat()
        require(stat.S_ISREG(opened.st_mode) and stat.S_ISREG(current.st_mode) and
                0 < opened.st_size <= limit and
                (opened.st_dev, opened.st_ino) == (initial.st_dev, initial.st_ino) == (current.st_dev, current.st_ino),
                "detached verification input digest/size/type mismatch")
        hasher = hashlib.sha256()
        count = 0
        # Only a fresh private destination may be created. After copying,
        # subprocesses read the snapshot, never the original pathname.
        if destination is not None:
            output_fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                                getattr(os, "O_BINARY", 0), 0o600)
        else:
            output_fd = None
        try:
            while count <= limit:
                chunk = os.read(fd, min(64 * 1024, limit + 1 - count))
                if not chunk:
                    break
                count += len(chunk)
                require(count <= limit, "detached verification input digest/size/type mismatch")
                hasher.update(chunk)
                if output_fd is not None:
                    # os.write may accept fewer bytes than requested.
                    remaining = memoryview(chunk)
                    while remaining:
                        written = os.write(output_fd, remaining)
                        require(written > 0, "detached verification snapshot write failed")
                        remaining = remaining[written:]
        finally:
            if output_fd is not None:
                os.close(output_fd)
        require(count > 0 and count == opened.st_size, "detached verification input digest/size/type mismatch")
        return hasher.hexdigest()
    except OSError:
        raise VerificationError("detached verification input unavailable") from None
    finally:
        if fd is not None:
            os.close(fd)


def decimal(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9]{1,20}", value), "invalid signature timestamp")
    return int(value)


def check_signature_armor(data):
    require(0 < len(data) <= MAX_SIGNATURE, "detached signature size invalid")
    try:
        text = data.decode("ascii", errors="strict").replace("\r\n", "\n")
    except UnicodeDecodeError:
        raise VerificationError("detached signature encoding invalid") from None
    require("\r" not in text and "\x00" not in text, "detached signature encoding invalid")
    lines = text.removesuffix("\n").split("\n")
    begin, end = "-----BEGIN PGP SIGNATURE-----", "-----END PGP SIGNATURE-----"
    require(lines[0] == begin and lines[-1] == end and lines.count(begin) == 1 and lines.count(end) == 1,
            "expected exactly one detached signature armor block")


def parse_key_listing(data, now, policy):
    records = [line.split(":") for line in data.splitlines()]
    primaries = [r for r in records if r[0] == "pub"]
    require(len(primaries) == 1 and not any(r[0] in {"sub", "sec", "ssb"} for r in records),
            "expected exactly one public primary and no unapproved subkeys")
    pub = primaries[0]
    fps = [r[9] for r in records if r[0] == "fpr" and len(r) > 9]
    require(fps == [policy.fingerprint] and len(pub) > 11 and pub[1] not in {"r", "e", "d", "i"} and
            pub[3] == "22" and "s" in pub[11] and decimal(pub[5]) == policy.created and policy.created <= now and
            (not pub[6] or decimal(pub[6]) > now), "pinned signing key identity/validity mismatch")


def parse_status(data, now, policy):
    records = []
    for line in data.splitlines():
        require(line.startswith("[GNUPG:] "), "unexpected GPG status output")
        parts = line[len("[GNUPG:] "):].split()
        require(parts and parts[0] in ALLOWED_STATUS, "GPG emitted non-allowlisted signature status")
        records.append(parts)
    def only(kind):
        return [r for r in records if r[0] == kind]

    require(len(only("NEWSIG")) == len(only("GOODSIG")) == len(only("VALIDSIG")) == 1,
            "expected exactly one valid detached signature")
    good = only("GOODSIG")[0]
    valid = only("VALIDSIG")[0]
    require(len(good) >= 2 and good[1] in {policy.fingerprint, policy.fingerprint[-16:]} and len(valid) == 11 and
            valid[1] == policy.fingerprint and valid[10] == policy.fingerprint and
            valid[5] == "4" and valid[6] == "0" and valid[7] == "22" and
            valid[8] in HASH_ALGORITHMS and valid[9] == "00",
            "signature is not the confirmed primary signer with allowed algorithm/class")
    created, expires = decimal(valid[3]), decimal(valid[4])
    require(policy.created <= created <= now and (expires == 0 or expires > now),
            "signature timestamps invalid or expired")
    return {"signer_fingerprint": valid[1], "primary_fingerprint": valid[10],
            "hash_algorithm": valid[8], "signature_class": valid[9], "created": created, "expires": expires}


def validate_evidence(evidence, policy, *, expected_payload_sha256, expected_signature_sha256, now=None):
    """Validate transported evidence shape and hash bindings, not cryptography.

    Callers additionally bind this evidence to the exact authenticated workflow
    receipt and artifact set. This method cannot make a fabricated receipt true.
    """
    now = int(time.time()) if now is None else now
    require(isinstance(expected_payload_sha256, str) and HEX_SHA256.fullmatch(expected_payload_sha256) and
            isinstance(expected_signature_sha256, str) and HEX_SHA256.fullmatch(expected_signature_sha256),
            "invalid expected signature evidence digest")
    require(isinstance(evidence, dict) and set(evidence) == {
        "payload_sha256", "signature_sha256", "signer_fingerprint", "primary_fingerprint",
        "hash_algorithm", "signature_class", "created", "expires"
    } and evidence["payload_sha256"] == expected_payload_sha256 and
            evidence["signature_sha256"] == expected_signature_sha256 and
            evidence["signer_fingerprint"] == policy.fingerprint and
            evidence["primary_fingerprint"] == policy.fingerprint and
            isinstance(evidence["hash_algorithm"], str) and evidence["hash_algorithm"] in HASH_ALGORITHMS and
            evidence["signature_class"] == "00" and type(evidence["created"]) is int and
            type(evidence["expires"]) is int and policy.created <= evidence["created"] <= now and
            (evidence["expires"] == 0 or evidence["expires"] > now),
            "invalid pinned detached signature evidence")


def gpg_env(home):
    # Use only executable/system path data, never ambient GNUPGHOME, agents,
    # GPG options, secret-related variables or provider credentials.
    keep = {"PATH", "SystemRoot", "WINDIR", "ComSpec", "PATHEXT", "SystemDrive"}
    env = {k: v for k, v in os.environ.items() if k.lower() in {x.lower() for x in keep}}
    env.update(GNUPGHOME=str(home), HOME=str(home), USERPROFILE=str(home),
               TMPDIR=str(home), TEMP=str(home), TMP=str(home), LANG="C", LC_ALL="C")
    return env


class PinnedGpg:
    def __init__(self, home, policy, now=None):
        self.policy = policy
        self.home = home
        self.now = int(time.time()) if now is None else now
        require(home.is_dir() and not home.is_symlink() and not any(home.iterdir()), "GPG home must be fresh")
        if os.name == "posix":
            home.chmod(0o700)
        executable = shutil.which("gpg")
        require(executable is not None, "GnuPG unavailable on this host")
        self.command = [executable, "--no-options", "--batch", "--no-tty", "--no-autostart",
                        "--homedir", str(home), "--no-default-keyring", "--no-auto-key-retrieve",
                        "--no-auto-key-import", "--auto-key-locate", "clear"]
        self.env = gpg_env(home)
        self.keyring = home / "pinned-public.gpg"
        require(policy.key.is_file() and not policy.key.is_symlink() and
                0 < policy.key.stat().st_size <= MAX_PUBLIC_KEY, "invalid pinned public key input")
        key_bytes = policy.key.read_bytes()
        require(len(key_bytes) <= MAX_PUBLIC_KEY and hashlib.sha256(key_bytes).hexdigest() == policy.sha256,
                "pinned public key digest mismatch")
        # Inspect/dearmor the exact verified snapshot, not a path that could
        # change between the digest check and subprocess calls.
        snapshot = home / "pinned-public.asc"
        with snapshot.open("xb") as output:
            output.write(key_bytes)
        version = self.run("--version").splitlines()[0]
        require(version.startswith("gpg (GnuPG) "), "unsupported GnuPG executable")
        packets = self.packet_types(snapshot)
        require(packets == ["public key packet", "user ID packet", "signature packet"], "unexpected public key packets")
        key_listing = self.run("--with-colons", "--with-fingerprint", "--with-subkey-fingerprint", "--show-keys", str(snapshot))
        parse_key_listing(key_listing, self.now, policy)
        self.run("--dearmor", "--output", str(self.keyring), str(snapshot))
        require(self.keyring.is_file(), "public keyring unavailable")

    def run(self, *args):
        try:
            result = subprocess.run([*self.command, *args], env=self.env, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, timeout=30, check=False)
            require(result.returncode == 0 and len(result.stdout) <= 256 * 1024,
                    "GnuPG command failed (no provider data or GPG output logged)")
            return result.stdout.decode("utf-8", errors="strict")
        except (OSError, subprocess.TimeoutExpired, UnicodeDecodeError):
            raise VerificationError("GnuPG execution/output unavailable") from None

    def packet_types(self, file):
        return re.findall(r"(?m)^:([^:\n]+):", self.run("--list-packets", str(file)))

    def verify(self, payload, signature, *, expected_payload_sha256, expected_signature_sha256):
        # Hash the actual copied bytes, not just the mutable source paths.
        for expected in (expected_payload_sha256, expected_signature_sha256):
            require(isinstance(expected, str) and HEX_SHA256.fullmatch(expected),
                    "detached verification input digest/size/type mismatch")
        require(self.home.is_dir() and not self.home.is_symlink() and
                (os.name != "posix" or stat.S_IMODE(self.home.stat().st_mode) & 0o077 == 0),
                "isolated GPG home is no longer private")
        with tempfile.TemporaryDirectory(prefix="verify-", dir=self.home) as directory:
            private = pathlib.Path(directory)
            if os.name == "posix":
                private.chmod(0o700)
            payload_copy, signature_copy = private / "payload", private / "signature.asc"
            require(bounded_digest(payload, MAX_PAYLOAD, payload_copy) == expected_payload_sha256 and
                    bounded_digest(signature, MAX_SIGNATURE, signature_copy) == expected_signature_sha256,
                    "detached verification input digest/size/type mismatch")
            check_signature_armor(signature_copy.read_bytes())
            require(self.packet_types(signature_copy) == ["signature packet"], "detached signature packet count/type mismatch")
            status = self.run("--keyring", str(self.keyring), "--trust-model", "always", "--status-fd", "1",
                              "--verify", str(signature_copy), str(payload_copy))
            result = parse_status(status, self.now, self.policy)
            require(bounded_digest(payload_copy, MAX_PAYLOAD) == expected_payload_sha256 and
                    bounded_digest(signature_copy, MAX_SIGNATURE) == expected_signature_sha256,
                    "private signature verification snapshot changed")
            # Originals may be used later by the caller. Re-check their bytes
            # through regular descriptors as a non-atomic later-use check.
            require(bounded_digest(payload, MAX_PAYLOAD) == expected_payload_sha256 and
                    bounded_digest(signature, MAX_SIGNATURE) == expected_signature_sha256,
                    "signed source bytes changed during verification")
        evidence = {"payload_sha256": expected_payload_sha256, "signature_sha256": expected_signature_sha256, **result}
        validate_evidence(evidence, self.policy, expected_payload_sha256=expected_payload_sha256,
                          expected_signature_sha256=expected_signature_sha256, now=self.now)
        return evidence
