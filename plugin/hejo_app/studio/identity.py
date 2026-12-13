"""신뢰한 실행 관리자가 고정한 프로세스 인스턴스와 코드 해시만 허용한다."""
import ctypes as c
import re
import sys
from contextlib import ExitStack

from .guard import require
from .ipc import AuditTokenPolicy


def _matches(token, cdhash, *, leaf_hash=None):
    """Security.framework의 동적 코드 확인. PID로 다시 조회하지 않는다."""
    if sys.platform != "darwin" or type(token) is not bytes or len(token) != 32:
        return False
    if not isinstance(cdhash, str) or not re.fullmatch("[a-f0-9]{40}", cdhash):
        return False
    expression = f'cdhash H"{cdhash}"'
    if leaf_hash is not None:
        if not isinstance(leaf_hash, str) or not re.fullmatch("[a-f0-9]{40}", leaf_hash):
            return False
        expression += f' and identifier "app.hejo.HEJO" and certificate leaf = H"{leaf_hash}"'
    cf = c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    sec = c.CDLL("/System/Library/Frameworks/Security.framework/Security")
    ptr, flags = c.c_void_p, c.c_uint32
    out = c.POINTER(ptr)
    cf.CFRelease.argtypes = [ptr]
    cf.CFRelease.restype = None
    cf.CFDataCreate.argtypes = [ptr, c.c_char_p, c.c_long]
    cf.CFDataCreate.restype = ptr
    cf.CFDictionaryCreate.argtypes = [ptr, out, out, c.c_long, ptr, ptr]
    cf.CFDictionaryCreate.restype = ptr
    cf.CFStringCreateWithCString.argtypes = [ptr, c.c_char_p, flags]
    cf.CFStringCreateWithCString.restype = ptr
    sec.SecCodeCopyGuestWithAttributes.argtypes = [ptr, ptr, flags, out]
    sec.SecRequirementCreateWithString.argtypes = [ptr, flags, out]
    sec.SecCodeCheckValidity.argtypes = [ptr, flags, ptr]
    with ExitStack() as stack:
        def own(value):
            require(value, 403)
            stack.callback(cf.CFRelease, value)
            return value

        key = ptr.in_dll(sec, "kSecGuestAttributeAudit")
        value = ptr(own(cf.CFDataCreate(None, token, len(token))))
        attrs = own(cf.CFDictionaryCreate(None, c.byref(key), c.byref(value), 1, None, None))
        code = ptr()
        if sec.SecCodeCopyGuestWithAttributes(None, attrs, 0, c.byref(code)) != 0:
            return False
        own(code)
        text = own(cf.CFStringCreateWithCString(None, expression.encode("ascii"), 0x08000100))
        requirement = ptr()
        if sec.SecRequirementCreateWithString(text, 0, c.byref(requirement)) != 0:
            return False
        own(requirement)
        return sec.SecCodeCheckValidity(code, 0, requirement) == 0


def pinned_peer(token: bytes, cdhash: str, *, profile=None):
    """인수는 신뢰된 시작 경로에서만 전달한다. 소켓 최초 접속으로 등록하지 않는다."""
    require(type(token) is bytes and len(token) == 32 and any(token), 403)
    require(isinstance(cdhash, str) and re.fullmatch("[a-f0-9]{40}", cdhash), 403)
    require(profile is None or isinstance(profile, str) and profile.strip(), 403)

    def verify(_pid, observed):
        if observed != token or not _matches(observed, cdhash):
            return None
        return True if profile is None else profile

    return AuditTokenPolicy(verify)
