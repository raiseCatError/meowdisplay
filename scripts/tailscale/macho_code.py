"""Compares two Mach-O binaries whose code signatures were removed (verify-app-bundle.sh).

  python3 -I macho_code.py EMBEDDED VERIFIED   exit 0 when they are the same code

`codesign --remove-signature` truncates the signature but keeps `__LINKEDIT`'s vmsize, which the
signer had sized for its own signature: a team signature reserves more than an ad-hoc one. That one
field, found by walking each slice's load commands, is the only difference allowed. Both files must
be 64-bit Mach-O (thin or fat), carry no code signature, have exactly one `__LINKEDIT` per slice
whose vmsize covers its file size by at most `MAX_RESERVATION`, and match byte for byte otherwise.
"""
import struct
import sys

FAT_MAGIC = 0xCAFEBABE
MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D
# A signature reservation is tens of KiB; anything near this is not one.
MAX_RESERVATION = 1 << 20


class NotComparable(Exception):
    pass


def slices(data):
    if len(data) < 8:
        raise NotComparable("too short for a Mach-O file")
    if struct.unpack_from(">I", data, 0)[0] == FAT_MAGIC:
        count = struct.unpack_from(">I", data, 4)[0]
        if not 1 <= count <= 4:
            raise NotComparable(f"{count} architectures")
        out = []
        for i in range(count):
            _, _, offset, size, _ = struct.unpack_from(">iiIII", data, 8 + 20 * i)
            if offset + size > len(data):
                raise NotComparable("a slice runs past the end of the file")
            out.append((offset, size))
        return out
    return [(0, len(data))]


def linkedit_vmsize_offsets(data):
    """The file offset of each slice's `__LINKEDIT` vmsize field."""
    offsets = []
    for start, size in slices(data):
        end = start + size
        if size < 32 or struct.unpack_from("<I", data, start)[0] != MH_MAGIC_64:
            raise NotComparable("a slice is not a 64-bit Mach-O image")
        ncmds, sizeofcmds = struct.unpack_from("<II", data, start + 16)
        cursor, commands_end = start + 32, start + 32 + sizeofcmds
        if commands_end > end:
            raise NotComparable("load commands run past the slice")
        found = []
        for _ in range(ncmds):
            if cursor + 8 > commands_end:
                raise NotComparable("load commands run past their size")
            cmd, cmdsize = struct.unpack_from("<II", data, cursor)
            if cmdsize < 8 or cursor + cmdsize > commands_end:
                raise NotComparable("a load command has a bad size")
            if cmd == LC_CODE_SIGNATURE:
                raise NotComparable("a code signature is still present")
            if cmd == LC_SEGMENT_64 and cmdsize >= 72 and data[cursor + 8:cursor + 24].rstrip(b"\0") == b"__LINKEDIT":
                _, vmsize, _, filesize = struct.unpack_from("<QQQQ", data, cursor + 24)
                if not filesize <= vmsize <= filesize + MAX_RESERVATION:
                    raise NotComparable("__LINKEDIT's vmsize is not its file size plus a signature reservation")
                found.append(cursor + 32)
            cursor += cmdsize
        if len(found) != 1:
            raise NotComparable(f"{len(found)} __LINKEDIT segments in a slice")
        offsets.append(found[0])
    return offsets


def same_code(embedded, verified):
    """None when the two are the same code, else why not."""
    try:
        offsets = linkedit_vmsize_offsets(embedded)
        if linkedit_vmsize_offsets(verified) != offsets or len(embedded) != len(verified):
            return "the layouts differ"
    except NotComparable as error:
        return str(error)
    except struct.error:
        return "truncated Mach-O data"
    a, b = bytearray(embedded), bytearray(verified)
    for offset in offsets:
        a[offset:offset + 8] = b[offset:offset + 8] = bytes(8)
    return None if a == b else "the code differs"


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: macho_code.py EMBEDDED VERIFIED")
    with open(sys.argv[1], "rb") as f1, open(sys.argv[2], "rb") as f2:
        reason = same_code(f1.read(), f2.read())
    if reason:
        print(reason, file=sys.stderr)
        sys.exit(1)
