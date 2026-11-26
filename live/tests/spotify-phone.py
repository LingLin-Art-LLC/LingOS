#!/usr/bin/env python3
"""A stand-in for the Spotify app on a phone, for live/tests/spotify-test.sh: asks a Spotify
Connect zeroconf endpoint for getInfo, then hands it made-up credentials with addUser, encrypted
the way the app does it (librespot-discovery's server.rs + Credentials::with_blob, inverted):

  inner = AES-192-ECB(key = sha1(pbkdf2_sha1(sha1(device_id), username, 256, 20)) || be32(20),
                      chained blob: 0x49 len username 0x50 auth_type 0x51 len auth_data)
  outer = iv || AES-128-CTR(hmac_sha1(sha1(dh_shared)[:16], "encryption")[:16], iv, base64(inner))
             || hmac_sha1(hmac_sha1(base, "checksum"), ciphertext)

usage: spotify-phone.py http://127.0.0.1:45455/   (prints getInfo and the addUser answer)
"""
import base64, hashlib, hmac, json, os, sys, urllib.parse, urllib.request
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

P = int("ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74020bbea63b139b22514a08798e3404dd"
        "ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245e485b576625e7ec6f44c42e9a63a3620ffffffffffffffff", 16)

def i2b(x):
    return x.to_bytes((x.bit_length() + 7) // 8, "big")

def varint(n):
    return bytes([n]) if n < 0x80 else bytes([(n & 0x7f) | 0x80, n >> 7])

def inner_blob(username, typ, auth, device_id):
    d = b"\x49" + varint(len(username)) + username.encode() + b"\x50" + varint(typ) + b"\x51" + varint(len(auth)) + auth
    d += b"\0" * (-len(d) % 16)
    d = bytearray(d)
    for j in range(16, len(d)):
        d[j] ^= d[j - 16]
    secret = hashlib.sha1(device_id.encode()).digest()
    k20 = hashlib.pbkdf2_hmac("sha1", secret, username.encode(), 256, 20)
    key = hashlib.sha1(k20).digest() + (20).to_bytes(4, "big")
    enc = Cipher(algorithms.AES(key), modes.ECB()).encryptor()
    return base64.b64encode(enc.update(bytes(d)) + enc.finalize())

def main():
    base = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:45455/"
    info = json.loads(urllib.request.urlopen(base + "?action=getInfo", timeout=10).read())
    print("getInfo:", info.get("remoteName"), info.get("deviceID"), "publicKey", len(base64.b64decode(info["publicKey"])), "bytes")
    gs = int.from_bytes(base64.b64decode(info["publicKey"]), "big")
    priv = int.from_bytes(os.urandom(95), "little")
    pub = pow(2, priv, P)
    shared = i2b(pow(gs, priv, P))
    b = hashlib.sha1(shared).digest()[:16]
    ck = hmac.new(b, b"checksum", hashlib.sha1).digest()
    ek = hmac.new(b, b"encryption", hashlib.sha1).digest()[:16]
    iv = os.urandom(16)
    user = "phone-test-user"
    auth = bytes(range(64))
    inner = inner_blob(user, 1, auth, info["deviceID"])
    c = Cipher(algorithms.AES(ek), modes.CTR(iv)).encryptor()
    ct = c.update(inner) + c.finalize()
    blob = iv + ct + hmac.new(ck, ct, hashlib.sha1).digest()
    form = urllib.parse.urlencode({"action": "addUser", "userName": user, "blob": base64.b64encode(blob), "clientKey": base64.b64encode(i2b(pub))})
    r = urllib.request.urlopen(base, data=form.encode(), timeout=10).read()
    print("addUser:", r.decode())

main()
