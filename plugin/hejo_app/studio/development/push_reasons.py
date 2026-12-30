"""푸시가 막힌 이유 코드를 사람이 읽을 문장으로 바꾼다. 검토 창과 진행 알림이 같은 문장을 쓴다.

문장에는 사용자가 실제로 할 수 있는 일만 적고 코드 글자·경로·저장소 주소·커밋을 넣지 않는다.
"""

from __future__ import annotations

import re
from collections.abc import Iterable

_MARKS = re.compile(r"[\\`*_~\[\]()<>@#|!]")   # 앞에 \가 붙으면 맥과 웹앱이 서식이 아니라 글자로 그리는 기호(계약 1.11절)
_SEND = "아래 문장을 이 개발의 Paseo 대화에 보내 "
_REPORT = "푸시 대상을 다시 보고해 줘."
_ONE_TARGET = "이 개발의 저장소에서 {branch}에 올릴 커밋 하나만 정해 " + _REPORT
# 코드 → (무엇이 막혔는지, 사용자가 할 일, 그 Paseo 대화에 붙여 넣을 문장 또는 None). 적힌 순서대로 보인다.
_REASONS: dict[str, tuple[str, str, str | None]] = {
    "not_a_repository": (
        "서버에서 이 개발의 작업 폴더를 git 저장소로 열지 못했어요.",
        "서버에 작업 폴더가 그대로 있는지 확인한 뒤 푸시 검토를 다시 여세요.", None),
    "remote_unknown": (
        "원격 저장소의 {branch} 브랜치를 읽지 못했어요.",
        "서버의 네트워크와 git 로그인을 확인한 뒤 푸시 검토를 다시 여세요.", None),
    "remote_mismatch": (
        "푸시를 보내는 곳이 원격을 읽는 저장소 하나로 맞춰져 있지 않아요.",
        "서버에서 작업 폴더의 git 설정을 열어 푸시 주소를 원격을 읽는 주소와 글자까지 같은 것 하나로 맞춘 뒤 푸시 검토를 다시 여세요. "
        "같은 저장소라도 하나는 HTTPS, 하나는 SSH처럼 표기가 다르면 막히니 한 가지로 맞추세요.", None),
    "remote_changed": (
        "푸시를 보낼 저장소의 주소가 그사이 바뀌었거나, 승인할 때 주소를 확인하지 않았어요.",
        "서버에서 작업 폴더의 git 설정에 있는 원격 주소가 맞는지 확인한 뒤 푸시 검토를 다시 열어 새로 승인하세요.", None),
    "remote_unreported": (
        "Paseo가 푸시를 보낼 저장소의 주소를 알려 주지 않아 확인하지 못했어요.",
        "서버의 Paseo와 개발 흐름 플러그인을 업데이트한 뒤 푸시 검토를 다시 여세요.", None),
    "wrong_branch": (
        "작업 폴더가 {branch} 브랜치에 있지 않아요.",
        "서버에서 작업 폴더를 {branch} 브랜치로 바꾼 뒤 푸시 검토를 다시 여세요.", None),
    "multiple_targets": (
        "푸시 대상이 하나로 정해지지 않았어요.", _SEND + "푸시 대상을 하나로 정하게 하세요.", _ONE_TARGET),
    "outside_target": (
        "푸시 대상이 이 개발에 정해진 저장소와 브랜치가 아니에요.", _SEND + "푸시 대상을 바로잡게 하세요.", _ONE_TARGET),
    "head_moved": (
        "작업 폴더의 지금 커밋이 승인할 커밋과 달라요.", _SEND + "올릴 커밋을 다시 정하게 하세요.",
        "작업 폴더의 지금 커밋이 푸시 대상과 다르니 올릴 커밋을 확인해 시험한 뒤 " + _REPORT),
    "uncommitted_changes": (
        "커밋하지 않은 변경이 남아 있어요.", _SEND + "남은 변경을 마무리하게 하세요.",
        "커밋하지 않은 변경이 있으니 확인해서 필요한 것을 커밋하고 시험한 뒤 " + _REPORT),
    "base_moved": (
        "이 개발을 시작한 기준 커밋이 지금 작업에 들어 있지 않아요.", _SEND + "최신 {branch}에 맞추게 하세요.",
        "작업을 시작한 기준이 달라졌으니 최신 {branch}에 맞추고 시험한 뒤 " + _REPORT),
    "remote_moved": (
        "원격 {branch}이 이 작업보다 앞서 있어요.", _SEND + "최신 {branch}에 맞추게 하세요.",
        "원격 {branch}이 앞서 있으니 최신 {branch}에 맞추고 시험한 뒤 " + _REPORT),
    "outside_paths": (
        "이 개발에 허용된 범위 밖의 파일이 바뀌었어요.", _SEND + "그 변경을 빼게 하세요.",
        "허용된 범위 밖의 변경을 커밋에서 빼고 시험한 뒤 " + _REPORT),
    "no_changes": (
        "올릴 새 커밋이 없어요.", "바뀐 것이 있어야 하면 아래 문장을 이 개발의 Paseo 대화에 보내세요.",
        "올릴 새 커밋이 없으니 빠뜨린 변경이 있는지 확인해 커밋하고 시험한 뒤 " + _REPORT),
    "shared_checkout": (
        "다른 개발이 같은 작업 폴더를 쓰고 있어요.", "그 개발이 끝날 때까지 기다린 뒤 푸시 검토를 다시 여세요.", None),
    "too_many_devices": (
        "등록된 기기가 16대를 넘어 푸시를 승인할 수 없어요.",
        "맥 앱 설정의 ‘에이전트 관리’에서 ‘개발팀장’을 열고 안 쓰는 기기의 등록을 해제하세요.", None),
    "no_device": (
        "푸시를 승인할 기기가 등록되지 않았어요.", "맥 앱 설정의 ‘에이전트 관리’에서 ‘개발팀장’을 열고 이 맥을 등록하세요.", None),
}
_UNKNOWN = ("푸시 전 확인에서 막혔어요.", "푸시 검토를 다시 열어 보고, 계속 막히면 이 개발의 Paseo 대화에서 상태를 물어보세요.", None)


def reasons(codes: Iterable[str], branch: str) -> list[dict]:
    """막힌 코드마다 {code, title, action, say}. 순서는 표의 순서이고 모르는 코드는 맨 뒤다."""
    codes = set(codes)
    ordered = [code for code in _REASONS if code in codes] + sorted(codes - _REASONS.keys())
    result = []
    for code in ordered:
        title, action, say = (text and text.format(branch=branch) for text in _REASONS.get(code, _UNKNOWN))
        result.append({"code": code, "title": title, "action": action, "say": say})
    return result


def literal(text: str) -> str:
    """대화 글에 넣는 값을 화면에 글자 그대로 보이게 적는다. 브랜치 이름의 `_`가 기울임으로 읽혀 사라지지 않게 한다."""
    return _MARKS.sub(r"\\\g<0>", text)


def relay(items: list[dict]) -> str:
    """`reasons`의 결과를 진행 알림의 본문으로 묶는다. 보낼 문장은 이유들 뒤에 모으고, 같은 글은 한 번만 쓴다."""
    lines = list(dict.fromkeys(f"- {literal(item['title'])}\n  할 일: {literal(item['action'])}" for item in items))
    says = list(dict.fromkeys(literal(item["say"]) for item in items if item["say"]))
    if says:
        lines += ["Paseo 대화에 보낼 문장:", *(f"- {say}" for say in says)]
    return "\n".join(lines)
