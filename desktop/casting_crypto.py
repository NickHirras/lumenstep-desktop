# SPDX-License-Identifier: GPL-2.0-or-later
"""Pure-stdlib + OpenSSL 3 (libcrypto) cryptographic helpers for AirPlay 2 / HAP
and Cast Streaming.

Provides TLV8 framing, HKDF-SHA512, RFC 5054 3072-bit SRP-6a (SHA-512),
X25519/Ed25519 via libcrypto EVP_PKEY, ChaCha20-Poly1305 AEAD, AES-128-CTR, and
the length-prefixed HAPEncryptedSocket control channel wrapper.
"""
from __future__ import annotations

import ctypes
import ctypes.util
import hashlib
import hmac
import secrets
import socket
import struct
import time

# HAP TLV8 tag constants
TLV_METHOD = 0x00
TLV_IDENTIFIER = 0x01
TLV_SALT = 0x02
TLV_PUBLIC_KEY = 0x03
TLV_PROOF = 0x04
TLV_ENCRYPTED_DATA = 0x05
TLV_STATE = 0x06
TLV_ERROR = 0x07
TLV_RETRY_DELAY = 0x08
TLV_SIGNATURE = 0x0A
TLV_FLAGS = 0x13

HAP_FLAG_TRANSIENT = 0x10

# RFC 5054 3072-bit safe prime group (N, g=5) used by HomeKit / AirPlay 2.
SRP_N_HEX = (
    'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E08'
    '8A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B'
    '302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9'
    'A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE6'
    '49286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8'
    'FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D'
    '670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C'
    '180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718'
    '3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D'
    '04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7D'
    'B3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D226'
    '1AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C'
    'BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFC'
    'E0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF'
)
SRP_N = int(SRP_N_HEX, 16)
SRP_G = 5
SRP_N_LEN = 384

_NID_X25519 = 1034
_NID_ED25519 = 1087
_EVP_CTRL_AEAD_SET_IVLEN = 0x09
_EVP_CTRL_AEAD_GET_TAG = 0x10
_EVP_CTRL_AEAD_SET_TAG = 0x11

_libcrypto = None


def _crypto():
    """Lazily bind OpenSSL 3 libcrypto functions with explicit 64-bit signatures."""
    global _libcrypto
    if _libcrypto is not None:
        return _libcrypto
    name = ctypes.util.find_library('crypto') or 'libcrypto.so.3'
    lib = ctypes.CDLL(name)
    c_vp = ctypes.c_void_p
    c_cp = ctypes.c_char_p
    c_sz = ctypes.c_size_t
    c_int = ctypes.c_int

    lib.EVP_PKEY_CTX_new_id.argtypes = [c_int, c_vp]
    lib.EVP_PKEY_CTX_new_id.restype = c_vp
    lib.EVP_PKEY_CTX_new.argtypes = [c_vp, c_vp]
    lib.EVP_PKEY_CTX_new.restype = c_vp
    lib.EVP_PKEY_CTX_free.argtypes = [c_vp]
    lib.EVP_PKEY_CTX_free.restype = None
    lib.EVP_PKEY_free.argtypes = [c_vp]
    lib.EVP_PKEY_free.restype = None
    lib.EVP_PKEY_keygen_init.argtypes = [c_vp]
    lib.EVP_PKEY_keygen_init.restype = c_int
    lib.EVP_PKEY_keygen.argtypes = [c_vp, ctypes.POINTER(c_vp)]
    lib.EVP_PKEY_keygen.restype = c_int
    lib.EVP_PKEY_new_raw_private_key.argtypes = [c_int, c_vp, c_cp, c_sz]
    lib.EVP_PKEY_new_raw_private_key.restype = c_vp
    lib.EVP_PKEY_new_raw_public_key.argtypes = [c_int, c_vp, c_cp, c_sz]
    lib.EVP_PKEY_new_raw_public_key.restype = c_vp
    lib.EVP_PKEY_get_raw_private_key.argtypes = [c_vp, c_vp, ctypes.POINTER(c_sz)]
    lib.EVP_PKEY_get_raw_private_key.restype = c_int
    lib.EVP_PKEY_get_raw_public_key.argtypes = [c_vp, c_vp, ctypes.POINTER(c_sz)]
    lib.EVP_PKEY_get_raw_public_key.restype = c_int
    lib.EVP_PKEY_derive_init.argtypes = [c_vp]
    lib.EVP_PKEY_derive_init.restype = c_int
    lib.EVP_PKEY_derive_set_peer.argtypes = [c_vp, c_vp]
    lib.EVP_PKEY_derive_set_peer.restype = c_int
    lib.EVP_PKEY_derive.argtypes = [c_vp, c_vp, ctypes.POINTER(c_sz)]
    lib.EVP_PKEY_derive.restype = c_int

    lib.EVP_MD_CTX_new.argtypes = []
    lib.EVP_MD_CTX_new.restype = c_vp
    lib.EVP_MD_CTX_free.argtypes = [c_vp]
    lib.EVP_MD_CTX_free.restype = None
    lib.EVP_DigestSignInit.argtypes = [c_vp, ctypes.POINTER(c_vp), c_vp, c_vp, c_vp]
    lib.EVP_DigestSignInit.restype = c_int
    lib.EVP_DigestSign.argtypes = [c_vp, c_vp, ctypes.POINTER(c_sz), c_cp, c_sz]
    lib.EVP_DigestSign.restype = c_int
    lib.EVP_DigestVerifyInit.argtypes = [c_vp, ctypes.POINTER(c_vp), c_vp, c_vp, c_vp]
    lib.EVP_DigestVerifyInit.restype = c_int
    lib.EVP_DigestVerify.argtypes = [c_vp, c_cp, c_sz, c_cp, c_sz]
    lib.EVP_DigestVerify.restype = c_int

    lib.EVP_sha1.argtypes = []
    lib.EVP_sha1.restype = c_vp
    lib.EVP_sha256.argtypes = []
    lib.EVP_sha256.restype = c_vp
    lib.d2i_X509.argtypes = [c_vp, ctypes.POINTER(c_cp), ctypes.c_long]
    lib.d2i_X509.restype = c_vp
    lib.X509_get_pubkey.argtypes = [c_vp]
    lib.X509_get_pubkey.restype = c_vp
    lib.X509_free.argtypes = [c_vp]
    lib.X509_free.restype = None
    lib.ERR_clear_error.argtypes = []
    lib.ERR_clear_error.restype = None

    lib.EVP_chacha20_poly1305.argtypes = []
    lib.EVP_chacha20_poly1305.restype = c_vp
    lib.EVP_CIPHER_CTX_new.argtypes = []
    lib.EVP_CIPHER_CTX_new.restype = c_vp
    lib.EVP_CIPHER_CTX_free.argtypes = [c_vp]
    lib.EVP_CIPHER_CTX_free.restype = None
    lib.EVP_EncryptInit_ex.argtypes = [c_vp, c_vp, c_vp, c_cp, c_cp]
    lib.EVP_EncryptInit_ex.restype = c_int
    lib.EVP_EncryptUpdate.argtypes = [c_vp, c_vp, ctypes.POINTER(c_int), c_cp, c_int]
    lib.EVP_EncryptUpdate.restype = c_int
    lib.EVP_EncryptFinal_ex.argtypes = [c_vp, c_vp, ctypes.POINTER(c_int)]
    lib.EVP_EncryptFinal_ex.restype = c_int
    lib.EVP_DecryptInit_ex.argtypes = [c_vp, c_vp, c_vp, c_cp, c_cp]
    lib.EVP_DecryptInit_ex.restype = c_int
    lib.EVP_DecryptUpdate.argtypes = [c_vp, c_vp, ctypes.POINTER(c_int), c_cp, c_int]
    lib.EVP_DecryptUpdate.restype = c_int
    lib.EVP_DecryptFinal_ex.argtypes = [c_vp, c_vp, ctypes.POINTER(c_int)]
    lib.EVP_DecryptFinal_ex.restype = c_int
    lib.EVP_CIPHER_CTX_ctrl.argtypes = [c_vp, c_int, c_int, c_vp]
    lib.EVP_CIPHER_CTX_ctrl.restype = c_int
    lib.EVP_aes_128_ctr.argtypes = []
    lib.EVP_aes_128_ctr.restype = c_vp
    lib.EVP_aes_128_cbc.argtypes = []
    lib.EVP_aes_128_cbc.restype = c_vp
    lib.EVP_CIPHER_CTX_set_padding.argtypes = [c_vp, c_int]
    lib.EVP_CIPHER_CTX_set_padding.restype = c_int

    _libcrypto = lib
    return lib


# --- TLV8 ---

def tlv8_encode(pairs: list[tuple[int, bytes]] | dict[int, bytes]) -> bytes:
    """Encode HAP TLV8 items, splitting values > 255 bytes into consecutive fragments."""
    items = pairs.items() if isinstance(pairs, dict) else pairs
    out = bytearray()
    for tag, value in items:
        if not 0 <= tag <= 255:
            raise ValueError(f'TLV8 tag out of range: {tag}')
        raw = bytes(value)
        if not raw:
            out.append(tag)
            out.append(0)
            continue
        pos = 0
        while pos < len(raw):
            chunk = raw[pos:pos + 255]
            out.append(tag)
            out.append(len(chunk))
            out.extend(chunk)
            pos += len(chunk)
    return bytes(out)


def tlv8_decode(data: bytes) -> dict[int, bytes]:
    """Decode HAP TLV8 bytes, concatenating consecutive fragments of identical tags."""
    out: dict[int, bytearray] = {}
    pos = 0
    total = len(data)
    prev_tag = None
    while pos < total:
        if pos + 2 > total:
            raise ValueError('Truncated TLV8 header')
        tag = data[pos]
        length = data[pos + 1]
        pos += 2
        if pos + length > total:
            raise ValueError('Truncated TLV8 value')
        val = data[pos:pos + length]
        pos += length
        if tag == 0xFF and length == 0:
            prev_tag = None
            continue
        if prev_tag == tag and tag in out:
            out[tag].extend(val)
        else:
            out[tag] = bytearray(val)
        prev_tag = tag
    return {tag: bytes(buf) for tag, buf in out.items()}


# --- HKDF-SHA512 ---

def hkdf_sha512(ikm: bytes, salt: bytes, info: bytes, length: int = 32) -> bytes:
    """RFC 5869 HKDF using HMAC-SHA-512."""
    if not salt:
        salt = b'\x00' * 64
    prk = hmac.new(salt, ikm, hashlib.sha512).digest()
    okm = bytearray()
    t = b''
    counter = 1
    while len(okm) < length:
        t = hmac.new(prk, t + info + bytes([counter]), hashlib.sha512).digest()
        okm.extend(t)
        counter += 1
    return bytes(okm[:length])


# --- X25519 / Ed25519 ---

def _evp_keygen(nid: int) -> tuple[bytes, bytes]:
    lib = _crypto()
    ctx = lib.EVP_PKEY_CTX_new_id(nid, None)
    if not ctx:
        raise RuntimeError('EVP_PKEY_CTX_new_id failed')
    pkey = ctypes.c_void_p()
    try:
        if lib.EVP_PKEY_keygen_init(ctx) != 1:
            raise RuntimeError('EVP_PKEY_keygen_init failed')
        if lib.EVP_PKEY_keygen(ctx, ctypes.byref(pkey)) != 1 or not pkey.value:
            raise RuntimeError('EVP_PKEY_keygen failed')
        priv = ctypes.create_string_buffer(32)
        priv_len = ctypes.c_size_t(32)
        pub = ctypes.create_string_buffer(32)
        pub_len = ctypes.c_size_t(32)
        if lib.EVP_PKEY_get_raw_private_key(pkey, priv, ctypes.byref(priv_len)) != 1:
            raise RuntimeError('EVP_PKEY_get_raw_private_key failed')
        if lib.EVP_PKEY_get_raw_public_key(pkey, pub, ctypes.byref(pub_len)) != 1:
            raise RuntimeError('EVP_PKEY_get_raw_public_key failed')
        return priv.raw[:priv_len.value], pub.raw[:pub_len.value]
    finally:
        if pkey.value:
            lib.EVP_PKEY_free(pkey)
        lib.EVP_PKEY_CTX_free(ctx)


def x25519_keypair() -> tuple[bytes, bytes]:
    return _evp_keygen(_NID_X25519)


def x25519_shared_secret(priv32: bytes, peer_pub32: bytes) -> bytes:
    if len(priv32) != 32 or len(peer_pub32) != 32:
        raise ValueError('X25519 keys must be 32 bytes')
    lib = _crypto()
    pkey = lib.EVP_PKEY_new_raw_private_key(_NID_X25519, None, priv32, 32)
    peer = lib.EVP_PKEY_new_raw_public_key(_NID_X25519, None, peer_pub32, 32)
    ctx = None
    try:
        if not pkey or not peer:
            raise RuntimeError('Failed loading X25519 key material')
        ctx = lib.EVP_PKEY_CTX_new(pkey, None)
        if not ctx or lib.EVP_PKEY_derive_init(ctx) != 1:
            raise RuntimeError('EVP_PKEY_derive_init failed')
        if lib.EVP_PKEY_derive_set_peer(ctx, peer) != 1:
            raise RuntimeError('EVP_PKEY_derive_set_peer failed')
        secret = ctypes.create_string_buffer(32)
        slen = ctypes.c_size_t(32)
        if lib.EVP_PKEY_derive(ctx, secret, ctypes.byref(slen)) != 1:
            raise RuntimeError('EVP_PKEY_derive failed')
        return secret.raw[:slen.value]
    finally:
        if ctx:
            lib.EVP_PKEY_CTX_free(ctx)
        if peer:
            lib.EVP_PKEY_free(peer)
        if pkey:
            lib.EVP_PKEY_free(pkey)


def ed25519_keypair() -> tuple[bytes, bytes]:
    return _evp_keygen(_NID_ED25519)


def ed25519_public_from_private(priv32: bytes) -> bytes:
    if len(priv32) != 32:
        raise ValueError('Ed25519 private key must be 32 bytes')
    lib = _crypto()
    pkey = lib.EVP_PKEY_new_raw_private_key(_NID_ED25519, None, priv32, 32)
    if not pkey:
        raise RuntimeError('Invalid Ed25519 private key')
    try:
        pub = ctypes.create_string_buffer(32)
        plen = ctypes.c_size_t(32)
        if lib.EVP_PKEY_get_raw_public_key(pkey, pub, ctypes.byref(plen)) != 1:
            raise RuntimeError('EVP_PKEY_get_raw_public_key failed')
        return pub.raw[:plen.value]
    finally:
        lib.EVP_PKEY_free(pkey)


def ed25519_sign(priv32: bytes, message: bytes) -> bytes:
    if len(priv32) != 32:
        raise ValueError('Ed25519 private key must be 32 bytes')
    lib = _crypto()
    pkey = lib.EVP_PKEY_new_raw_private_key(_NID_ED25519, None, priv32, 32)
    ctx = lib.EVP_MD_CTX_new()
    try:
        if not pkey or not ctx:
            raise RuntimeError('Failed initializing Ed25519 sign')
        if lib.EVP_DigestSignInit(ctx, None, None, None, pkey) != 1:
            raise RuntimeError('EVP_DigestSignInit failed')
        sig = ctypes.create_string_buffer(64)
        slen = ctypes.c_size_t(64)
        if lib.EVP_DigestSign(ctx, sig, ctypes.byref(slen), message, len(message)) != 1:
            raise RuntimeError('EVP_DigestSign failed')
        return sig.raw[:slen.value]
    finally:
        if ctx:
            lib.EVP_MD_CTX_free(ctx)
        if pkey:
            lib.EVP_PKEY_free(pkey)


def ed25519_verify(pub32: bytes, message: bytes, signature64: bytes) -> bool:
    if len(pub32) != 32 or len(signature64) != 64:
        return False
    lib = _crypto()
    pkey = lib.EVP_PKEY_new_raw_public_key(_NID_ED25519, None, pub32, 32)
    ctx = lib.EVP_MD_CTX_new()
    try:
        if not pkey or not ctx:
            return False
        if lib.EVP_DigestVerifyInit(ctx, None, None, None, pkey) != 1:
            return False
        return lib.EVP_DigestVerify(ctx, signature64, 64, message, len(message)) == 1
    finally:
        if ctx:
            lib.EVP_MD_CTX_free(ctx)
        if pkey:
            lib.EVP_PKEY_free(pkey)


def certificate_signed(cert_der: bytes, message: bytes, signature: bytes, *, sha256: bool) -> bool:
    """Whether the key of this X.509 certificate signed `message`. Who issued
    the certificate, and when it expires, are not looked at."""
    lib = _crypto()
    data = ctypes.c_char_p(cert_der)
    cert = lib.d2i_X509(None, ctypes.byref(data), len(cert_der))
    pkey = lib.X509_get_pubkey(cert) if cert else None
    ctx = lib.EVP_MD_CTX_new()
    try:
        if not pkey or not ctx:
            return False
        digest = lib.EVP_sha256() if sha256 else lib.EVP_sha1()
        if lib.EVP_DigestVerifyInit(ctx, None, digest, None, pkey) != 1:
            return False
        return lib.EVP_DigestVerify(ctx, signature, len(signature), message, len(message)) == 1
    finally:
        if ctx:
            lib.EVP_MD_CTX_free(ctx)
        if pkey:
            lib.EVP_PKEY_free(pkey)
        if cert:
            lib.X509_free(cert)
        lib.ERR_clear_error()           # what failed stays out of the next TLS error


# --- ChaCha20-Poly1305 AEAD ---

def aes128_ctr(key16: bytes, counter16: bytes, data: bytes) -> bytes:
    """AES-128 in counter mode. The same call encrypts and decrypts."""
    if len(key16) != 16 or len(counter16) != 16:
        raise ValueError('Invalid AES-128-CTR key or counter length')
    if not data:
        return b''
    lib = _crypto()
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError('EVP_CIPHER_CTX_new failed')
    try:
        if lib.EVP_EncryptInit_ex(ctx, lib.EVP_aes_128_ctr(), None, key16, counter16) != 1:
            raise RuntimeError('EVP_EncryptInit_ex AES-128-CTR failed')
        out = ctypes.create_string_buffer(len(data) + 16)
        out_len = ctypes.c_int(0)
        if lib.EVP_EncryptUpdate(ctx, out, ctypes.byref(out_len), data, len(data)) != 1:
            raise RuntimeError('EVP_EncryptUpdate AES-128-CTR failed')
        return out.raw[:out_len.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def aes128_cbc(key16: bytes, iv16: bytes, blocks: bytes, *, decrypt: bool = False) -> bytes:
    """Whole 16-byte blocks through AES-128, each chained to the one before. Nothing is padded."""
    if len(key16) != 16 or len(iv16) != 16 or len(blocks) % 16:
        raise ValueError('Invalid AES-128-CBC key, start or length')
    if not blocks:
        return b''
    lib = _crypto()
    start, update = ((lib.EVP_DecryptInit_ex, lib.EVP_DecryptUpdate) if decrypt
                     else (lib.EVP_EncryptInit_ex, lib.EVP_EncryptUpdate))
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError('EVP_CIPHER_CTX_new failed')
    try:
        if start(ctx, lib.EVP_aes_128_cbc(), None, key16, iv16) != 1 or lib.EVP_CIPHER_CTX_set_padding(ctx, 0) != 1:
            raise RuntimeError('AES-128-CBC could not be started')
        out = ctypes.create_string_buffer(len(blocks) + 16)
        out_len = ctypes.c_int(0)
        if update(ctx, out, ctypes.byref(out_len), blocks, len(blocks)) != 1 or out_len.value != len(blocks):
            raise RuntimeError('AES-128-CBC failed')
        return out.raw[:out_len.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def chacha20_poly1305_encrypt(key32: bytes, nonce12: bytes, plaintext: bytes, aad: bytes = b'') -> bytes:
    if len(key32) != 32 or len(nonce12) != 12:
        raise ValueError('Invalid ChaCha20-Poly1305 key or nonce length')
    lib = _crypto()
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError('EVP_CIPHER_CTX_new failed')
    try:
        if lib.EVP_EncryptInit_ex(ctx, lib.EVP_chacha20_poly1305(), None, None, None) != 1:
            raise RuntimeError('EVP_EncryptInit_ex cipher failed')
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_AEAD_SET_IVLEN, 12, None) != 1:
            raise RuntimeError('EVP_CTRL_AEAD_SET_IVLEN failed')
        if lib.EVP_EncryptInit_ex(ctx, None, None, key32, nonce12) != 1:
            raise RuntimeError('EVP_EncryptInit_ex key/nonce failed')
        out_len = ctypes.c_int(0)
        if aad:
            if lib.EVP_EncryptUpdate(ctx, None, ctypes.byref(out_len), aad, len(aad)) != 1:
                raise RuntimeError('EVP_EncryptUpdate AAD failed')
        ct_buf = ctypes.create_string_buffer(max(1, len(plaintext) + 16))
        total = 0
        if plaintext:
            if lib.EVP_EncryptUpdate(ctx, ct_buf, ctypes.byref(out_len), plaintext, len(plaintext)) != 1:
                raise RuntimeError('EVP_EncryptUpdate data failed')
            total += out_len.value
        fin_buf = ctypes.create_string_buffer(16)
        if lib.EVP_EncryptFinal_ex(ctx, fin_buf, ctypes.byref(out_len)) != 1:
            raise RuntimeError('EVP_EncryptFinal_ex failed')
        ct = ct_buf.raw[:total] + fin_buf.raw[:out_len.value]
        tag = ctypes.create_string_buffer(16)
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_AEAD_GET_TAG, 16, tag) != 1:
            raise RuntimeError('EVP_CTRL_AEAD_GET_TAG failed')
        return ct + tag.raw
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def chacha20_poly1305_decrypt(key32: bytes, nonce12: bytes, data_with_tag: bytes, aad: bytes = b'') -> bytes:
    if len(key32) != 32 or len(nonce12) != 12 or len(data_with_tag) < 16:
        raise ValueError('Invalid ChaCha20-Poly1305 decrypt input')
    ct = data_with_tag[:-16]
    tag = data_with_tag[-16:]
    lib = _crypto()
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError('EVP_CIPHER_CTX_new failed')
    try:
        if lib.EVP_DecryptInit_ex(ctx, lib.EVP_chacha20_poly1305(), None, None, None) != 1:
            raise RuntimeError('EVP_DecryptInit_ex cipher failed')
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_AEAD_SET_IVLEN, 12, None) != 1:
            raise RuntimeError('EVP_CTRL_AEAD_SET_IVLEN failed')
        if lib.EVP_DecryptInit_ex(ctx, None, None, key32, nonce12) != 1:
            raise RuntimeError('EVP_DecryptInit_ex key/nonce failed')
        out_len = ctypes.c_int(0)
        if aad:
            if lib.EVP_DecryptUpdate(ctx, None, ctypes.byref(out_len), aad, len(aad)) != 1:
                raise ValueError('AAD verification failed')
        pt_buf = ctypes.create_string_buffer(max(1, len(ct) + 16))
        total = 0
        if ct:
            if lib.EVP_DecryptUpdate(ctx, pt_buf, ctypes.byref(out_len), ct, len(ct)) != 1:
                raise ValueError('Decryption failed')
            total += out_len.value
        tag_buf = ctypes.create_string_buffer(tag, 16)
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_AEAD_SET_TAG, 16, tag_buf) != 1:
            raise ValueError('Set tag failed')
        fin_buf = ctypes.create_string_buffer(16)
        if lib.EVP_DecryptFinal_ex(ctx, fin_buf, ctypes.byref(out_len)) != 1:
            raise ValueError('ChaCha20-Poly1305 authentication tag mismatch')
        return pt_buf.raw[:total] + fin_buf.raw[:out_len.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)


def rsa_oaep_encrypt(modulus: int, exponent: int, message: bytes) -> bytes:
    """RSA with OAEP padding over SHA-1 and no label (RFC 8017, 7.1.1)."""
    def mask(seed: bytes, size: int) -> bytes:
        return b''.join(hashlib.sha1(seed + struct.pack('>I', i)).digest() for i in range(-(-size // 20)))[:size]

    def mixed(a: bytes, b: bytes) -> bytes:
        return bytes(x ^ y for x, y in zip(a, b))

    size = (modulus.bit_length() + 7) // 8
    room = size - 42 - len(message)
    if room < 0:
        raise ValueError('Too long for this key')
    data = hashlib.sha1(b'').digest() + bytes(room) + b'\x01' + message
    seed = secrets.token_bytes(20)
    data = mixed(data, mask(seed, len(data)))
    seed = mixed(seed, mask(data, 20))
    return pow(int.from_bytes(seed + data, 'big'), exponent, modulus).to_bytes(size, 'big')


# --- RFC 5054 3072-bit SRP-6a (SHA-512) for HAP / AirPlay 2 ---

def _srp_h(*parts: bytes) -> bytes:
    h = hashlib.sha512()
    for p in parts:
        h.update(p)
    return h.digest()


def _pad_n(val: int) -> bytes:
    return val.to_bytes(SRP_N_LEN, 'big')


def _srp_k() -> int:
    return int.from_bytes(_srp_h(_pad_n(SRP_N), _pad_n(SRP_G)), 'big')


def _srp_bytes(val: int) -> bytes:
    """A number as the proofs hash it: no leading zeros. Only k and u are
    computed over numbers padded to the size of N. A receiver refuses a proof
    made any other way, which is every proof where g was padded."""
    return val.to_bytes((val.bit_length() + 7) // 8 or 1, 'big')


def _srp_xor_hn_hg() -> bytes:
    hn = _srp_h(_srp_bytes(SRP_N))
    hg = _srp_h(_srp_bytes(SRP_G))
    return bytes(a ^ b for a, b in zip(hn, hg))


def _srp_x(salt: bytes, username: str, pin: str) -> int:
    inner = _srp_h(f'{username}:{pin}'.encode('utf-8'))
    return int.from_bytes(_srp_h(salt, inner), 'big')


class HAPSRPClient:
    """RFC 5054 3072-bit SRP-6a client with SHA-512 for AirPlay 2 pair-setup."""

    def __init__(self, username: str = 'Pair-Setup', pin: str = '3939'):
        self.username = username
        self.pin = pin
        self.a = int.from_bytes(secrets.token_bytes(32), 'big') or 1
        self.A = pow(SRP_G, self.a, SRP_N)
        self.salt = b''
        self.B = 0
        self.session_key = b''
        self.client_proof = b''
        self.expected_server_proof = b''

    @property
    def public_key(self) -> bytes:
        return _pad_n(self.A)

    def process_challenge(self, salt: bytes, server_public: bytes) -> bytes:
        self.salt = bytes(salt)
        self.B = int.from_bytes(server_public, 'big')
        if self.B % SRP_N == 0:
            raise ValueError('Invalid SRP server public key B')
        u = int.from_bytes(_srp_h(_pad_n(self.A), _pad_n(self.B)), 'big')
        if u == 0:
            raise ValueError('Invalid SRP scrambling parameter u')
        k = _srp_k()
        x = _srp_x(self.salt, self.username, self.pin)
        base = (self.B - (k * pow(SRP_G, x, SRP_N))) % SRP_N
        S = pow(base, self.a + u * x, SRP_N)
        self.session_key = _srp_h(_srp_bytes(S))
        self.client_proof = _srp_h(
            _srp_xor_hn_hg(),
            _srp_h(self.username.encode('utf-8')),
            self.salt,
            _srp_bytes(self.A),
            _srp_bytes(self.B),
            self.session_key,
        )
        self.expected_server_proof = _srp_h(_srp_bytes(self.A), self.client_proof, self.session_key)
        return self.client_proof

    def verify_server(self, server_proof: bytes) -> bool:
        return hmac.compare_digest(self.expected_server_proof, bytes(server_proof))


class HAPSRPServer:
    """RFC 5054 3072-bit SRP-6a verifier/server used in AirPlay 2 loopback tests."""

    def __init__(self, username: str = 'Pair-Setup', pin: str = '3939', salt: bytes | None = None):
        self.username = username
        self.salt = bytes(salt) if salt is not None else secrets.token_bytes(16)
        x = _srp_x(self.salt, username, pin)
        self.v = pow(SRP_G, x, SRP_N)
        self.b = int.from_bytes(secrets.token_bytes(32), 'big') or 1
        k = _srp_k()
        self.B = (k * self.v + pow(SRP_G, self.b, SRP_N)) % SRP_N
        self.session_key = b''

    @property
    def public_key(self) -> bytes:
        return _pad_n(self.B)

    def verify_client(self, client_public: bytes, client_proof: bytes) -> bytes:
        A = int.from_bytes(client_public, 'big')
        if A % SRP_N == 0:
            raise ValueError('Invalid SRP client public key A')
        u = int.from_bytes(_srp_h(_pad_n(A), _pad_n(self.B)), 'big')
        S = pow((A * pow(self.v, u, SRP_N)) % SRP_N, self.b, SRP_N)
        self.session_key = _srp_h(_srp_bytes(S))
        expected = _srp_h(
            _srp_xor_hn_hg(),
            _srp_h(self.username.encode('utf-8')),
            self.salt,
            _srp_bytes(A),
            _srp_bytes(self.B),
            self.session_key,
        )
        if not hmac.compare_digest(expected, bytes(client_proof)):
            raise ValueError('SRP client proof mismatch')
        return _srp_h(_srp_bytes(A), client_proof, self.session_key)


# --- HAP Encrypted Control Socket ---

# The most a device's HTTP or RTSP answer may hold before and after its blank line.
MAX_HEAD = 64 * 1024
MAX_BODY = 1024 * 1024


def body_length(headers: dict[str, str]) -> int:
    """The length an answer announces, which must be a plain number within reason."""
    value = headers.get('content-length', '') or '0'
    if not (value.isascii() and value.isdigit() and len(value) <= 7 and int(value) <= MAX_BODY):
        raise ValueError('Not a length that can be read')
    return int(value)


def _recv_exact(sock: socket.socket, count: int, deadline: float | None = None) -> bytes:
    buf = bytearray()
    while len(buf) < count:
        if deadline is not None and time.monotonic() > deadline:
            raise TimeoutError('The answer took too long')
        chunk = sock.recv(count - len(buf))
        if not chunk:
            raise EOFError('Socket closed')
        buf.extend(chunk)
    return bytes(buf)


class HAPEncryptedSocket:
    """Wraps a TCP socket with HAP 2-byte-LE length-prefixed ChaCha20-Poly1305 frames."""

    def __init__(self, sock: socket.socket, shared_secret: bytes, *, is_server: bool = False):
        self.sock = sock
        c2s = hkdf_sha512(shared_secret, b'Control-Salt', b'Control-Write-Encryption-Key', 32)
        s2c = hkdf_sha512(shared_secret, b'Control-Salt', b'Control-Read-Encryption-Key', 32)
        if is_server:
            self.write_key, self.read_key = s2c, c2s
        else:
            self.write_key, self.read_key = c2s, s2c
        self.write_counter = 0
        self.read_counter = 0
        self._buf = bytearray()

    def sendall(self, plaintext: bytes) -> None:
        data = bytes(plaintext)
        pos = 0
        while pos < len(data):
            chunk = data[pos:pos + 1024]
            hdr = struct.pack('<H', len(chunk))
            nonce = b'\x00\x00\x00\x00' + struct.pack('<Q', self.write_counter)
            self.write_counter += 1
            enc = chacha20_poly1305_encrypt(self.write_key, nonce, chunk, aad=hdr)
            self.sock.sendall(hdr + enc)
            pos += len(chunk)

    def recv_decrypted(self, deadline: float | None = None) -> bytes:
        hdr = _recv_exact(self.sock, 2, deadline)
        (length,) = struct.unpack('<H', hdr)
        payload = _recv_exact(self.sock, length + 16, deadline)
        nonce = b'\x00\x00\x00\x00' + struct.pack('<Q', self.read_counter)
        self.read_counter += 1
        return chacha20_poly1305_decrypt(self.read_key, nonce, payload, aad=hdr)

    def read_http_message(self, seconds: float = 15.0) -> tuple[str, dict[str, str], bytes]:
        """Read one HTTP/RTSP request or response from the decrypted stream."""
        deadline = time.monotonic() + seconds
        while b'\r\n\r\n' not in self._buf:
            self._buf.extend(self.recv_decrypted(deadline))
            if len(self._buf) > MAX_HEAD + MAX_BODY:
                raise ValueError('The answer is too long')
        sep = self._buf.index(b'\r\n\r\n')
        head_raw = bytes(self._buf[:sep]).decode('latin-1')
        del self._buf[:sep + 4]
        lines = head_raw.split('\r\n')
        start_line = lines[0]
        headers: dict[str, str] = {}
        for line in lines[1:]:
            if ':' in line:
                k, v = line.split(':', 1)
                headers[k.strip().lower()] = v.strip()
        content_len = body_length(headers)
        while len(self._buf) < content_len:
            self._buf.extend(self.recv_decrypted(deadline))
        body = bytes(self._buf[:content_len])
        del self._buf[:content_len]
        return start_line, headers, body

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass
