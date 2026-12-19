"""06B private, disposable test workspace. No production profile access."""
import errno
import os
import stat
from contextlib import contextmanager
from pathlib import Path

from schedule_fixture import profile_lock
from test_copy import read_items, verify_items


@contextmanager
def exclusive(root):
    if (root != Path(os.environ["HOME"]) or not root.name.startswith("hejo-restore-")
            or Path(os.environ["HERMES_HOME"]) != root / "fixture"
            or root.is_symlink() or root.stat().st_uid != os.getuid() or root.stat().st_mode & 0o077):
        raise PermissionError("invalid trial root")
    with profile_lock(root) as acquired:
        if not acquired:
            raise BlockingIOError("restore in progress")
        yield root / "profile"


def remove_profile(profile):
    try:
        fd = os.open(profile, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return
    except OSError as exc:
        if exc.errno in (errno.ENOTDIR, errno.ELOOP):
            raise PermissionError("unsafe restore directory") from None
        raise
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError("unsafe restore directory")
        names = set(os.listdir(fd))
        if not names <= {"items.pending", "items.json"}:
            raise PermissionError("unexpected restore entry")
        # A crash after link() can leave both names for the same private file.
        entries = [os.stat(name, dir_fd=fd, follow_symlinks=False) for name in names]
        for entry in entries:
            links = sum(os.path.samestat(entry, other) for other in entries)
            if (not stat.S_ISREG(entry.st_mode) or entry.st_uid != os.getuid()
                    or entry.st_mode & 0o077 or entry.st_nlink != links):
                raise PermissionError("unsafe restore entry")
        for name in names:
            os.unlink(name, dir_fd=fd)
    finally:
        os.close(fd)
    profile.rmdir()


def cleanup(root):
    with exclusive(root) as profile:
        remove_profile(profile)


@contextmanager
def workspace(root):
    with exclusive(root) as profile:
        remove_profile(profile)
        profile.mkdir(mode=0o700)
        try:
            yield profile
        finally:
            remove_profile(profile)


def local_binding(employee):
    # Synthetic format only. Authenticate the recovery domain along with the employee.
    return b"local\0" + employee


def restore(root, archive, key, employee, expected, checkpoint=lambda stage: None, *, source=None):
    if type(source) is not str or source != "local":
        raise PermissionError("explicit local recovery required")
    items = read_items(archive, key, local_binding(employee))
    # Plaintext only ever lives in an unnamed staging file (test_copy.stage_private),
    # so a SIGKILL at any stage leaves at most an empty profile and an empty staging name.
    with workspace(root) as profile:
        checkpoint("empty")
        verify_items(profile, items, expected, checkpoint)
        checkpoint("verified")
