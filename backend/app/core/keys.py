"""Shape checks for identity keys and message signatures.

The phones make and check these; the server only makes sure what it stores
looks right (base64 of the right length), so a broken client can't store junk.
"""

import base64
import binascii

PUBLIC_KEY_BYTES = 32  # Ed25519 public key
SIGNATURE_BYTES = 64  # Ed25519 signature


def _decoded_length(value: str) -> int | None:
    try:
        return len(base64.b64decode(value, validate=True))
    except (binascii.Error, ValueError):
        return None


def check_public_key(value: str) -> str:
    if not isinstance(value, str) or _decoded_length(value) != PUBLIC_KEY_BYTES:
        raise ValueError("Identity key must be 32 bytes, base64")
    return value


def check_signature(value: str | None) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str) or _decoded_length(value) != SIGNATURE_BYTES:
        raise ValueError("Signature must be 64 bytes, base64")
    return value
