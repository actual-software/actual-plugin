"""Write a minisign signature of a file, signed by a Cloud KMS Ed25519 key.

usage: KMS_KEY=<key version resource name> minisign_kms.py FILE TAG PUBLIC_KEY > FILE.minisig
"""
import base64
import hashlib
import os
import subprocess
import sys
import tempfile
import time

SPKI_ED25519 = bytes.fromhex("302a300506032b6570032100")


def kms_signer(kms_key):
    key, _, version = kms_key.partition("/cryptoKeyVersions/")

    def sign(data):
        with tempfile.TemporaryDirectory() as d:
            src, out = os.path.join(d, "in"), os.path.join(d, "sig")
            with open(src, "wb") as f:
                f.write(data)
            subprocess.run(
                ["gcloud", "kms", "asymmetric-sign", "--key", key, "--version", version,
                 "--input-file", src, "--signature-file", out],
                check=True,
            )
            with open(out, "rb") as f:
                return f.read()

    return sign


def verify(pub, msg, sig):
    with tempfile.TemporaryDirectory() as d:
        paths = [os.path.join(d, n) for n in ("pub", "msg", "sig")]
        for path, data in zip(paths, (SPKI_ED25519 + pub, msg, sig)):
            with open(path, "wb") as f:
                f.write(data)
        subprocess.run(
            [os.environ.get("OPENSSL", "openssl"), "pkeyutl", "-verify", "-pubin", "-inkey", paths[0],
             "-keyform", "DER", "-rawin", "-in", paths[1], "-sigfile", paths[2]],
            check=True, stdout=subprocess.DEVNULL,
        )


def minisig(path, tag, public_key_file, sign, now=None):
    with open(public_key_file) as f:
        raw = base64.b64decode(f.read().splitlines()[1])
    key_id, pub = raw[2:10], raw[10:42]
    with open(path, "rb") as f:
        digest = hashlib.blake2b(f.read(), digest_size=64).digest()
    sig = sign(digest)
    comment = f"timestamp:{int(now or time.time())}\tfile:{os.path.basename(path)}\ttag:{tag}"
    global_sig = sign(sig + comment.encode())
    verify(pub, digest, sig)
    verify(pub, sig + comment.encode(), global_sig)
    return (
        "untrusted comment: signature from the actual-plugin release key\n"
        + base64.b64encode(b"ED" + key_id + sig).decode() + "\n"
        + f"trusted comment: {comment}\n"
        + base64.b64encode(global_sig).decode() + "\n"
    )


if __name__ == "__main__":
    file, tag, public_key = sys.argv[1:4]
    sys.stdout.write(minisig(file, tag, public_key, kms_signer(os.environ["KMS_KEY"])))
