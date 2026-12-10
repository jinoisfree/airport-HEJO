"""hejo_app: HEJO. Hermes 대시보드 플러그인(프로젝트·주제·채팅·허락·이벤트 API).

계약 원본은 저장소의 `docs/api-contract.md`다. 이 패키지는 Hermes 모듈을 `adapter.py` 한 곳에서만
(함수 안에서 지연) import하고, 나머지는 `HermesRunner`·`HermesAdmin` 인터페이스(`runner.py`) 뒤에서 동작한다.
"""

PLUGIN_ID = "hejo_app"
PLUGIN_VERSION = "1.0.0"
CONTRACT_VERSION = "1"
