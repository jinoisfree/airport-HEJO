"""인증된 앱 요청과 직원별 Vault 게이트웨이 사이의 일회 실행 경계."""

from __future__ import annotations

import asyncio

from . import errors, vault_gateway
from .head.vault_approval import VaultTickets
from .runner import HermesUnavailable


def _invalid() -> errors.ApiError:
    return errors.invalid_request("금고 요청을 확인해 주세요.")


class VaultService:
    def __init__(self):
        self._tickets = VaultTickets()

    async def handle(self, svc, session: str, body: dict, *, revisions: bool = False) -> dict:
        if not isinstance(session, str) or not session or not isinstance(body, dict):
            raise _invalid()
        profile, action, params = body.get("profile"), body.get("action"), body.get("params")
        if not isinstance(profile, str) or not profile.strip() or not isinstance(params, dict):
            raise _invalid()
        preparing = action == "prepare"
        if preparing:
            if body.keys() != {"profile", "action", "params"} or params.keys() != {"action"}:
                raise _invalid()
            action = params["action"]
        else:
            ticket = body.get("ticket")
            if (body.keys() != {"profile", "action", "params", "ticket"}
                    or not isinstance(ticket, str) or not ticket or not ticket.isascii()):
                raise _invalid()
        if not isinstance(action, str) or action not in vault_gateway.ACTIONS:
            raise _invalid()
        if not preparing and not self._tickets.reserve(ticket):
            raise _invalid()

        executing = False
        try:
            # 발급 후 퇴사하거나 내부 역할로 바뀐 직원은 실행 직전 다시 걸러 낸다.
            await svc._known_profile(profile)
            if preparing:
                return {"ticket": self._tickets.issue(session, profile, action)}

            def execute_once():
                # 스레드 풀에서 기다리는 동안에도 만료될 수 있다.
                if not self._tickets.consume(ticket, session, profile, action):
                    raise _invalid()
                if action in vault_gateway.MANAGER_CHANGES:
                    return vault_gateway.execute(svc.runner.pool, profile, action, params, revisions=revisions,
                                                 changes=svc.vault_requests.changes)
                return vault_gateway.execute(svc.runner.pool, profile, action, params, revisions=revisions)

            executing = True
            return await asyncio.to_thread(execute_once)
        except asyncio.CancelledError:
            # 직원 확인 또는 실행 스레드를 기다리던 요청은 취소 뒤 실행할 수 없다.
            if not preparing:
                self._tickets.consume(ticket, session, profile, action)
            raise
        except errors.ApiError as exc:
            if exc.code == "profile_not_found":
                failure = errors.ApiError(404, "profile_not_found", "Hermes에 없는 프로필입니다.")
            elif exc.code == "invalid_request":
                failure = _invalid()
            elif exc.code == "hermes_unavailable":
                failure = errors.hermes_unavailable()
            elif (executing and revisions and action == "update"
                  and exc.status == 409 and exc.code == "vault_revision_conflict"):
                failure = errors.ApiError(409, "vault_revision_conflict", "항목이 변경되었습니다. 목록을 다시 조회해 주세요.")
            else:
                failure = errors.hermes_error()
        except HermesUnavailable:
            failure = errors.hermes_unavailable()
        except Exception:
            failure = errors.hermes_error()
        if not preparing and not executing:
            self._tickets.consume(ticket, session, profile, action)
        # 직원 조회와 게이트웨이의 예외 원문을 예외 체인에도 남기지 않는다.
        raise failure
