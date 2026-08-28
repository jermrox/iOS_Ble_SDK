#!/usr/bin/env python3
"""Make a device-built static archive usable in an iOS Simulator link.

The vendored Veepoo static frameworks hold a mix of two member kinds, each of
which ld rejects for a simulator build for its own reason:

  Mach-O objects   carry LC_VERSION_MIN_IPHONEOS. vtool cannot rewrite that to a
                   simulator LC_BUILD_VERSION because objects have no room for
                   the larger command (16 -> 24 bytes). LC_SOURCE_VERSION is
                   also 16 bytes, so the command is retyped in place; the object
                   becomes platform-agnostic and ld infers iOS-simulator.

  LLVM bitcode     (this SDK was built with bitcode enabled) pins the target
                   triple inside the bitstream, so it is recompiled to a real
                   simulator Mach-O object with clang.

The archive is then rebuilt with libtool. Operates on a copy; the vendored
frameworks are never touched.
"""
import os, shutil, struct, subprocess, sys, tempfile

LC_VERSION_MIN_IPHONEOS, LC_SOURCE_VERSION, LC_BUILD_VERSION = 0x25, 0x2A, 0x32
PLATFORM_IOS_SIMULATOR = 7
MH_MAGIC_64 = 0xFEEDFACF
BITCODE_MAGICS = (0x0B17C0DE, 0xDEC04342)


def run(cmd, **kw):
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, **kw)


def magic_of(path):
    with open(path, 'rb') as fh:
        head = fh.read(4)
    return struct.unpack('<I', head)[0] if len(head) == 4 else 0


def patch_macho(path):
    """Retype the device platform command so ld stops rejecting the object."""
    buf = bytearray(open(path, 'rb').read())
    ncmds, = struct.unpack_from('<I', buf, 16)
    off, changed = 32, False
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', buf, off)
        if cmdsize < 8:
            break
        if cmd == LC_VERSION_MIN_IPHONEOS and cmdsize == 16:
            struct.pack_into('<II', buf, off, LC_SOURCE_VERSION, 16)
            struct.pack_into('<Q', buf, off + 8, 0)
            changed = True
        elif cmd == LC_BUILD_VERSION and cmdsize >= 24:
            struct.pack_into('<I', buf, off + 8, PLATFORM_IOS_SIMULATOR)
            changed = True
        off += cmdsize
    if changed:
        open(path, 'wb').write(buf)
    return changed


def recompile_bitcode(path, target, sdk):
    run(['xcrun', 'clang', '-target', target, '-isysroot', sdk,
         '-c', '-x', 'ir', path, '-o', path + '.o'], stderr=subprocess.DEVNULL)
    os.replace(path + '.o', path)


def main(archive, target, sdk):
    work = tempfile.mkdtemp(prefix='retarget-')
    try:
        shutil.copy(archive, os.path.join(work, 'input.a'))
        run(['ar', 'x', 'input.a'], cwd=work)
        os.remove(os.path.join(work, 'input.a'))

        members = sorted(os.listdir(work))
        if not members:
            sys.exit(f'{archive}: no members extracted')

        macho = bitcode = 0
        for name in members:
            path = os.path.join(work, name)
            magic = magic_of(path)
            if magic == MH_MAGIC_64:
                macho += patch_macho(path)
            elif magic in BITCODE_MAGICS:
                recompile_bitcode(path, target, sdk)
                bitcode += 1

        out = os.path.join(work, 'output.a')
        run(['xcrun', 'libtool', '-static', '-o', out]
            + [os.path.join(work, n) for n in members], stderr=subprocess.DEVNULL)
        shutil.copy(out, archive)
        print(f'  {len(members)} members: {macho} retyped, {bitcode} recompiled')
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit('usage: retarget-static-archive.py <archive> <target-triple> <sdk-path>')
    main(*sys.argv[1:])
