#!/usr/bin/env python3
"""HEJO 자료 백업을 새 폴더에 되살린다. 혼자 도는 파일이라 새 맥에도 이 파일 하나만 있으면 된다.

  uv run --no-project --python 3.14 --with cryptography python scripts/hermes/hejo-data.py restore <파일> <새 폴더>

- <파일>은 SSD의 `recall/backups/data-<날짜>.bin`이나 iCloud 폴더에서 받은 `hejo-data-<번호>.hejo`(암호를 묻는다)다.
- 이미 있는 폴더는 건드리지 않는다. 되살리지 못하면 새 폴더를 남기지 않는다.
- macOS의 파이썬에는 tarfile의 안전한 풀기와 cryptography가 없을 수 있어 uv로 부른다. 전체 순서는 README.md의 '새 맥에서 되살리는 순서'다.

종료 코드: 0 성공, 1 되살리지 못함, 2 사용법 오류
"""
from __future__ import annotations

import argparse
import getpass
import hashlib
import io
import os
import secrets
import shutil
import sqlite3
import sys
import tarfile
from contextlib import closing
from datetime import datetime, timedelta, timezone
from pathlib import Path

MAGIC = b"HEJO-RECALL-1"  # 맥 앱의 `RecallArchive`: 표지 | 소금 16 | 논스 12 | AES-GCM 암호문과 꼬리표
STAMP = "%Y-%m-%dT%H:%M:%SZ"
USE_UV = "`uv run --no-project --python 3.14 --with cryptography python`으로 다시 실행해 주세요."
GUIDE = """
옛 hejo_app 폴더가 있으면 백업에 담기지 않은 것을 새 폴더의 같은 자리로 복사해 주세요.
- gate.env (로그인·SSD·가계부 포트 설정. 없으면 새로 정해요)
- finance/devices.db (가계부 기기 인증. 없으면 휴대폰을 다시 등록해요)
- attachments/ (최근 7일의 첨부. 없으면 첨부가 있던 글은 파일을 다시 붙여 보내요)
- vault-devices.json, vault-staff-mode (금고를 쓰는 기기와 직원)
- push_vapid.pem (아이폰 알림의 서명 열쇠. 알림은 아이폰에서 다시 켜요)
- app-releases/ (맥 앱의 업데이트 파일)

새 맥에서는 HEJO와 Hermes를 같은 시점으로 되살려 주세요. Hermes가 더 옛 시점이면 줄 서 있던 글이 다시 실행될 수 있어요."""


class Stop(Exception):
    """되살리지 않고 멈추는 까닭."""


def unlock(data: bytes) -> bytes:
    try:
        from cryptography.exceptions import InvalidTag
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    except ImportError:
        raise Stop(f"이 파이썬에는 암호를 푸는 cryptography가 없어요. {USE_UV}") from None
    end = len(MAGIC) + 16
    password = getpass.getpass("복구 암호(입력해도 보이지 않아요): ")
    key = hashlib.pbkdf2_hmac("sha256", password.encode(), data[len(MAGIC):end], 600_000)
    try:
        return AESGCM(key).decrypt(data[end:end + 12], data[end + 12:], data[:end])
    except (InvalidTag, ValueError):
        raise Stop("암호가 틀렸거나 파일이 손상됐어요.") from None


def check(path: Path) -> None:
    with closing(sqlite3.connect(f"{path.resolve().as_uri()}?mode=rw", uri=True)) as db:
        if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise Stop("백업 안의 자료가 손상됐어요.")


def settle(folder: Path) -> list[str]:
    """새 서버로 켜기 전에 복원본을 한 번에 정리하고, 목록에서 뺀 헤드 파일의 이름을 돌려준다."""
    now = datetime.now(timezone.utc)
    cutoff = now.strftime(STAMP)
    with closing(sqlite3.connect(folder / "hejo.db")) as db, db:
        # 앱이 들고 있던 이벤트 자리를 이 DB의 것으로 여기지 않게 한다.
        db.execute("UPDATE meta SET value = ? WHERE key = 'db_epoch'", (secrets.token_hex(4),))
        # 기한이 지난 매일 작업은 켜자마자 돈다. 백업한 뒤 이미 돌았을 수 있으므로 다음 차례로 넘긴다.
        if db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'daily_jobs'").fetchone():
            for job, due in db.execute("SELECT id, due FROM daily_jobs WHERE due <= ?", (cutoff,)).fetchall():
                at = datetime.strptime(due, STAMP).replace(tzinfo=timezone.utc)
                at += timedelta(days=(now - at).days + 1)
                db.execute("UPDATE daily_jobs SET due = ? WHERE id = ?", (at.strftime(STAMP), job))
        # 신호의 반복 방식과 시간대는 서버가 안다. 복원 시각만 넘겨 첫 기동 때 그 뒤의 차례부터 받는다.
        if "signal" in {row[1] for row in db.execute("PRAGMA table_info(schedule_jobs)")}:
            if db.execute("SELECT 1 FROM schedule_jobs WHERE signal IS NOT NULL AND due <= ? "
                          "AND json_type(draft) IS NOT 'object'", (cutoff,)).fetchone():
                raise Stop("되살리지 못했어요. 백업에 있는 신호 예약의 내용이 손상됐어요.")
            db.execute("UPDATE schedule_jobs SET draft = json_set(draft, '$.restored_at', ?) "
                       "WHERE signal IS NOT NULL AND due <= ?", (cutoff, cutoff))
        lost = [(file_id, name) for file_id, name in db.execute("SELECT id, name FROM head_files ORDER BY seq")
                if not (folder / "head_files" / file_id).is_file()]
        db.executemany("DELETE FROM head_files WHERE id = ?", [(file_id,) for file_id, _ in lost])
    return [name for _, name in lost]


def restore(source: Path, folder: Path) -> list[str]:
    if os.path.lexists(folder):
        raise Stop("이미 있는 폴더예요. 새 폴더 이름을 적어 주세요.")
    if not hasattr(tarfile, "data_filter"):
        raise Stop(f"이 파이썬은 너무 오래됐어요. {USE_UV}")
    data = source.read_bytes()
    if data.startswith(MAGIC):
        data = unlock(data)
    body = memoryview(data)[32:]
    if hashlib.sha256(body).digest() != data[:32]:
        raise Stop("HEJO 자료 백업이 아니거나 손상된 파일이에요.")
    os.umask(0o077)
    folder.mkdir()
    try:
        with tarfile.open(fileobj=io.BytesIO(body), mode="r:gz") as tar:
            tar.extractall(folder, filter="data")
        check(folder / "hejo.db")
        ledger = folder / "finance" / "ledger.db"
        if ledger.exists():  # 가계부를 쓴 적이 없으면 원장이 없다
            check(ledger)
        return settle(folder)
    except BaseException:
        shutil.rmtree(folder)
        raise


def main() -> int:
    parser = argparse.ArgumentParser(description="HEJO 자료 백업을 새 폴더에 되살립니다.")
    parser.add_argument("command", choices=["restore"])
    parser.add_argument("source", type=Path, metavar="파일")
    parser.add_argument("folder", type=Path, metavar="새_폴더")
    args = parser.parse_args()
    try:
        lost = restore(args.source, args.folder)
    except Stop as exc:
        print(exc, file=sys.stderr)
        return 1
    except (OSError, sqlite3.Error, tarfile.TarError) as exc:
        print(f"되살리지 못했어요: {exc}", file=sys.stderr)
        return 1
    print(f"되살렸어요: {args.folder}")
    if lost:
        print("백업에 담기지 않아 목록에서 뺀 헤드 파일이에요.", *(f"- {name}" for name in lost), sep="\n")
    print(GUIDE)
    return 0


if __name__ == "__main__":
    sys.exit(main())
