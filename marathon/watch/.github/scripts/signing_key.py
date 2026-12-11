#!/usr/bin/env python3
"""Keeps the private key behind the Apple Distribution certificate, encrypted, on the `signing` branch.

The App Store Connect API can create certificates, but each one needs a private key that CI must reuse
on every run (otherwise each build creates a new certificate and Apple's limit is hit quickly). GitHub
Actions can't write repository secrets, so the key is generated once by the `asc provision` lane,
encrypted with the SIGNING_PASSPHRASE secret (PBKDF2-SHA256 + Fernet/AES), and stored on a separate
branch. Same model as fastlane match.

usage:
  SIGNING_PASSPHRASE=… signing_key.py generate OUT_FILE     # new RSA-2048 key, encrypted
  SIGNING_PASSPHRASE=… signing_key.py decrypt IN_FILE       # prints the PEM to stdout
"""
import base64
import hashlib
import os
import sys

from cryptography.fernet import Fernet, InvalidToken
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC

ITERATIONS = 390_000
MAGIC = b"sigkey1"


def _passphrase() -> str:
    """SIGNING_PASSPHRASE if set; otherwise derived from the App Store Connect private key.

    This project derives it (one secret fewer for the athlete to make and keep): the .p8 is a
    256-bit EC key that already lives in GitHub secrets, so the encryption is as strong as the
    secret that guards the API itself. Rotating the API key changes it: then delete the `signing`
    branch, revoke the old distribution certificate and run `tools/ci.sh asc provision` again.
    """
    passphrase = os.environ.get("SIGNING_PASSPHRASE", "")
    if passphrase:
        if len(passphrase) < 12:
            sys.exit("SIGNING_PASSPHRASE secret is shorter than 12 characters")
        return passphrase
    p8 = os.environ.get("ASC_PRIVATE_KEY") or os.environ.get("APP_STORE_CONNECT_PRIVATE_KEY") or ""
    p8 = "\n".join(line.strip() for line in p8.replace("\\n", "\n").strip().splitlines())
    if "PRIVATE KEY" not in p8:
        sys.exit("neither SIGNING_PASSPHRASE nor the App Store Connect private key is available")
    return hashlib.sha256(b"pacecoach-signing-v1\n" + p8.encode()).hexdigest()


def _fernet(salt: bytes) -> Fernet:
    passphrase = _passphrase()
    kdf = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt, iterations=ITERATIONS)
    return Fernet(base64.urlsafe_b64encode(kdf.derive(passphrase.encode())))


def generate(out_path: str) -> None:
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.TraditionalOpenSSL,  # "BEGIN RSA PRIVATE KEY", what codemagic expects
        serialization.NoEncryption(),
    )
    salt = os.urandom(16)
    token = _fernet(salt).encrypt(pem)
    with open(out_path, "wb") as fh:
        fh.write(MAGIC + b":" + base64.b64encode(salt) + b":" + token)


def decrypt(in_path: str) -> None:
    with open(in_path, "rb") as fh:
        magic, salt_b64, token = fh.read().strip().split(b":", 2)
    if magic != MAGIC:
        sys.exit("not a signing key file")
    try:
        pem = _fernet(base64.b64decode(salt_b64)).decrypt(token)
    except InvalidToken:
        sys.exit("could not decrypt the signing key: SIGNING_PASSPHRASE doesn't match the one used by `asc provision`")
    sys.stdout.write(pem.decode())


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("generate", "decrypt"):
        sys.exit(__doc__)
    {"generate": generate, "decrypt": decrypt}[sys.argv[1]](sys.argv[2])
