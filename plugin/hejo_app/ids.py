"""id 접두 + 짧은 임의 문자열(계약 3절). 클라이언트는 id를 불투명한 문자열로 다룬다."""

from __future__ import annotations

import secrets

PREFIXES = {
    "project": "proj_",
    "topic": "topic_",
    "message": "msg_",
    "delivery": "dlv_",
    "topic_session": "tsess_",
    "pending": "pnd_",
    "attachment": "att_",
    "activity": "act_",
    "head_file": "hfile_",
    "delegation": "dlg_",
    "artifact": "art_",
    "artifact_collection": "acol_",
    "agent_grant": "agr_",
    "setting_change": "set_",
    "setting_card": "scd_",
    "app_open": "opn_",
    "sms_card": "smc_",
    "choice_card": "chc_",
    "sms_wake": "swk_",
    "note": "note_",
    "topic_group": "tgrp_",
}


def new_id(kind: str) -> str:
    return PREFIXES[kind] + secrets.token_hex(6)
