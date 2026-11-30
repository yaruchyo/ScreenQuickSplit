"""Register final installations using LSRegisterURL and retire exact bundle paths."""

import ctypes
import os
import subprocess
from pathlib import Path

LSREGISTER = Path(
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework"
    "/Support/lsregister"
)


def register_bundle(bundle: Path) -> None:
    """Refresh this exact bundle's metadata through Apple's documented public API."""
    cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    services = ctypes.CDLL("/System/Library/Frameworks/CoreServices.framework/CoreServices")
    create = cf.CFURLCreateFromFileSystemRepresentation
    create.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_bool]
    create.restype = ctypes.c_void_p
    cf.CFRelease.argtypes = [ctypes.c_void_p]
    cf.CFRelease.restype = None
    register = services.LSRegisterURL
    register.argtypes = [ctypes.c_void_p, ctypes.c_bool]
    register.restype = ctypes.c_int32
    encoded = os.fsencode(bundle.absolute())
    url = create(None, encoded, len(encoded), True)
    if not url:
        raise RuntimeError(f"Cannot create registration URL: {bundle}")
    try:
        status = register(url, True)
        if status:
            raise RuntimeError(f"LSRegisterURL failed ({status}): {bundle}")
    finally:
        cf.CFRelease(url)


def unregister_bundle(bundle: Path) -> None:
    """Retire one path. Never rebuild or delete the system registry."""
    result = subprocess.run([str(LSREGISTER), "-u", str(bundle.absolute())],
                            capture_output=True, text=True)
    # kLSApplicationNotFoundErr: this exact temporary/retired path was never registered.
    if result.returncode and ": -10814" not in result.stdout + result.stderr:
        result.check_returncode()
