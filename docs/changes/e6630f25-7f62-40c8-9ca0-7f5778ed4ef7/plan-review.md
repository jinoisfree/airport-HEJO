# 계획 검증 기록

## 1회차: BLOCKED

- 검토한 계획: `handoff.md` 1판, 계획 지문 `0d20998be5615a383e3544743afec9bbde3f1d0cf6c489e0f07a3eef26b60f0d`
- 처리: 2026-12-22, 지적마다 Hermes v1.0.6 소스를 직접 읽고 대조했다. 차단 3건과 권고 5건을 모두 수용했고 반박·보류는 없다. 반영본은 `handoff.md` 2판이다.

| 지적 | 처분 | 확인한 사실 | 반영 |
| --- | --- | --- | --- |
| B1 유료 경로 차단이 계약·시험에 고정되지 않음 | 수용(보완안보다 강화) | 상태·세션 경로의 `profile`은 선택이고 빠지면 시작 프로필을 읽는다. `auto`는 구독 → API 키 → Nous 순서다. 추가로, `auth: api_key`로 열린 세션에는 `auth_fallback`도 `release_id`도 없어서 제안된 두 표시만으로는 걸러지지 않는다. ChatGPT 계정 경로만 `protocol: "frameless_bidi"`를 돌려준다. | 3절 1번에 `profile` 필수. 4.5절에 세 관문을 새로 두고 세 번째에 `protocol` 확인을 더했다. 모르는 값은 차단한다. 관문은 HejoCore `VoiceSessionGate` 한 곳이다. T-06·T-08에 프로필, `auth` 값별 차단, 세션 답 차단, 429를 명시했다. 설정이 두 관문 사이에 바뀌는 남은 위험도 적었다. |
| B2 시험 없는 수락 기준, 대응표 없음 | 수용 | 1판 T-04~T-06에 음소거, 비영속 저장소, CSP, 메시지 속 주소·토큰, 잠자기, 앱 종료, 이어가기 끔이 없었다. | 8절에 수락 기준 18개의 대응표를 넣고 빠진 항목을 T-04·T-05·T-06에 더했다. T-07은 갈래별 a·b·c로 나눴다. |
| B3 롤백 서술이 사실과 다름 | 수용 | `auxiliary.voice_chat`은 그 프로필의 모든 음성 턴에, `voice.gpt_live`는 Hermes 데스크톱 통화에도 적용된다. `PUT {}`는 기존 `auth`를 덮는다. | 4.3절에 영향 범위와 되돌리기를 적었다. 이전 값을 먼저 저장하고, `DELETE /head/voice`('음성대화 끄기')가 HEJO가 쓴 값만 되돌린다. 6절 롤백을 고쳐 썼다. 켜기 화면이 영향과 계정 방식 변경을 보여 주며, 누르기 전에는 쓰지 않는다(V05.AC-02·03). |
| R1 자료 소유가 흩어짐 | 수용 | 해당 자료가 3·4절에 나뉘어 있었다. | 4.6절 표로 모았다. UserDefaults의 서버 구분 키는 `db_epoch`(임의 값)이다. |
| R2 판정 상한과 증거 수준 누락 | 수용 | 30-verification 2절에 따라 다른 모델의 최종 검증 전에는 최대 부분 완료다. | 6절에 증거 번호와 판정 상한을 적고, 같은 모델 하위 에이전트의 검토를 독립 검토로 부르지 않게 고쳤다. |
| R3 fast의 필드 조합이 특이함 | 수용(설계 변경) | `voice_turn`은 `surface` 없이도 유효하고, Hermes 자체 음성대화가 쓰는 방식이다. GPT-Live 위임(`voice-live`)은 원래 모델을 유지하는 별개의 방식이다. | fast는 `voice_turn: true`만 보낸다. 통화 맥락은 fast·deep 모두 HEJO 맥락 블록으로 붙인다. 계약에서 `surface`·`voice_context`를 뺐다. T-09에 모델 확인 시나리오를 더했다. |
| R4 빈 파일이 갈래 소유와 겹쳐 보임 | 수용 | 1판은 갈래 폴더에 먼저 파일을 만들게 했다. | 빈 파일을 없앴다. `VoiceContracts.swift`의 `VoiceCalling`·`VoiceEngine`·`VoiceCallServer` 프로토콜과 JS 주입으로 대신한다. |
| R5 비공개 설정으로 얻은 시험 결과 | 수용 | 시험 코드가 `_setMockCaptureDevicesEnabled:`를 직접 부른다. | 4.1절과 10절에 한계를 적고, 제품 소스에 비공개 호출이 없는지 T-05에서 본다. |

## 2회차: APPROVED

- 검토한 계획: `handoff.md` 2판, 계획 지문 `280ca6bf31d91ad5d7b38ac8fea322b85037b577f39a4bfbac6e006adccf94ca`
- 처리: 2026-12-22. 권고 3건을 모두 수용했다. 갈래·담당 파일·계약 범위가 그대로라 `handoff.md`는 고치지 않는다. 아래 세부는 계획 4.2·4.5절보다 우선하는 **구현 지침**이며, 계약 커밋과 갈래 지시에 넣는다.

| 지적 | 처분 | 확인한 사실 | 구현 지침 |
| --- | --- | --- | --- |
| R6 fast에 말하기 안내가 두 번 붙음 | 수용 | `voice_turn`이면 Hermes가 `VOICE_TURN_NOTE`와 `voice.instructions`를 붙인다. | `voice_guide.py`는 deep에만 말하기 안내와 `context`를, fast에는 `context`만 붙인다. T-01에 "fast에 HEJO 말하기 안내 없음"을 더한다(SEND). |
| R7 '추론 없음'이 헤드 설정값에 달림 | 수용 | 기본값은 `none`이지만 프로필에서 바꿀 수 있고, HEJO가 쓰는 다섯 값에 들어 있지 않다. | 사용자가 정한 값일 수 있어 HEJO가 덮지 않는다. V02.AC-01의 '추론 없이'는 `auxiliary.voice_chat.reasoning_effort`가 기본값일 때를 전제로 한다. T-09에서 기본값으로 추론이 꺼지는지 확인하고 계약에 전제를 적는다(이 대화). |
| R8 세션 답의 `protocol`이 있는 최소 버전 | 수용 | 태그별로 확인했다. v1.0.2에는 상태의 `engines`·`auth`와 `protocol`이 없고, v1.0.3에는 `protocol`이 없다. **v1.0.4부터** 셋 다 있다. | 음성대화의 최소 Hermes는 v1.0.4다. HEJO 전체의 `hermes_min` 1.0.2는 올리지 않는다. `VoiceSessionGate`는 버전이 낮거나 상태에 `engines["gpt-live"]`가 없으면 세션을 열지 않고 `unsupported`로 답하며, 화면은 'Hermes 업데이트가 필요해요'를 보인다. '요금 보호' 안내는 v1.0.4 이상에서 값이 어긋날 때만 쓴다. 계약과 T-08에 넣는다(이 대화, 문구는 BAR). |
