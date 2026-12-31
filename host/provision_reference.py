"""
provision_reference.py - Python reference for the ESP side (protocol v2).

    python provision_reference.py                         # self-test + frames for the placeholder key
    python provision_reference.py <key_hex> <noise_hex>   # e.g. 123456789ABCDEF0 0123456789ABCDEF

Mirrors chaotic_gen.v / Aarya's logistic_gen.py. Prints the exact 10-byte frames the ESP
must send in answer to the FPGA's requests 0x4B (key) and 0x4E (noise).
"""
import sys
M64 = (1 << 64) - 1
ONE = 1 << 32
R   = 0x00000003FD70A3D7            # round(3.99 * 2^32)
TAG_KEY, TAG_NOISE = 0x4B, 0x4E

def step(x):
    s1 = (x * (ONE - x)) >> 32
    ns = ((R * s1) >> 32) & M64
    return ns, (ns >> 56) & 0xFF

def keystream(seed, n):
    st, out = seed & M64, []
    for _ in range(n):
        st, b = step(st); out.append(b)
    return out

def to_bytes_msb(v): return [(v >> (56 - 8 * i)) & 0xFF for i in range(8)]
def hexs(bs):        return " ".join(f"{b:02X}" for b in bs)

def encrypt_key(key, noise):
    return [k ^ s for k, s in zip(to_bytes_msb(key), keystream(noise, 8))]

def frame_checksum(tag, payload):
    c = tag
    for b in payload: c ^= b
    return c ^ 0xA5

def build_frame(tag, payload):
    return [tag] + list(payload) + [frame_checksum(tag, payload)]

def selftest():
    assert keystream(0x0123456789ABCDEF, 8) == [0xF7,0x8E,0x56,0x67,0xB1,0x15,0xF7,0x2E]
    assert encrypt_key(0xDEADBEEFCAFEF00D, 0x0123456789ABCDEF) == to_bytes_msb(0x2923E8887BEB0723)
    st = 0x123456789ABCDEF0
    for _ in range(57050): st, _b = step(st)
    assert st == 0xEE95828E30D93CA6, hex(st)
    enc = encrypt_key(0x123456789ABCDEF0, 0x0123456789ABCDEF)
    assert build_frame(TAG_KEY, enc)   == [0x4B,0xE5,0xBA,0x00,0x1F,0x2B,0xA9,0x29,0xDE,0xDB]
    assert build_frame(TAG_NOISE, to_bytes_msb(0x0123456789ABCDEF)) == [0x4E,0x01,0x23,0x45,0x67,0x89,0xAB,0xCD,0xEF,0xEB]
    print("self-test PASSED (keystream, key encryption, 57,050-step state, both frames)")

if __name__ == "__main__":
    selftest()
    key   = int(sys.argv[1], 16) if len(sys.argv) > 2 else 0x123456789ABCDEF0
    noise = int(sys.argv[2], 16) if len(sys.argv) > 2 else 0x0123456789ABCDEF
    enc = encrypt_key(key, noise)
    print(f"\nplaintext model key : {key:016X}")
    print(f"noise               : {noise:016X}")
    print(f"encrypted key       : {hexs(enc)}")
    print(f"answer to 0x4B (10 bytes): {hexs(build_frame(TAG_KEY, enc))}")
    print(f"answer to 0x4E (10 bytes): {hexs(build_frame(TAG_NOISE, to_bytes_msb(noise)))}")
