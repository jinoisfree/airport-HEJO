# 미니 관제실 입력창

[제안] [인계서](handoff.md)의 하단에 첨부 목록, 편집칸, 도구 한 줄을 둔다. 좁아지면 모델 이름을 줄이고 추론·권한을 보조 메뉴로 옮긴다. 첨부와 전송·중지는 계속 보인다. 주제가 없으면 주제 선택으로 안내하고 보관·읽기 전용이면 사유를 표시하고 변경을 막는다.

[확인] 각 항목의 근거는 현행 앱 소스다. [제안] 향후 각 항목은 인용한 파일에서 기존 동작을 재사용하거나 조정한다. 공통 배치 대상은 `Terminal/Views/SharedComposer/SharedComposer.swift:44`다. [수락 시험](acceptance.md)은 미실행이다.

## 14 자동 확장 입력 · AC-14 · T-14

편집 가능한 주제에서 입력·붙여넣기·창 폭 변경 시 줄바꿈을 포함해 1~6줄로 늘고 줄어든다. 넘치면 편집칸만 스크롤해 커서를 보인다. 한글 조합 중 Enter는 조합을 확정한다. 조합 후에는 기존 키 설정을 따르며 기본 Shift+Enter는 줄바꿈이다. 주제나 창을 바꿨다가 돌아오면 같은 주제의 글과 첨부만 메모리에서 복원한다.

근거와 대상은 높이 계산 `Terminal/Views/ComposerTextView.swift:108`, 조합 판정 `Terminal/Logic/ComposerKeyPolicy.swift:68`, 초안 `Terminal/Logic/ComposerDraft.swift:31`이다.

## 15 파일 첨부·제거 · AC-15 · T-15

＋로 파일을 고르거나 채팅에 끌어 놓거나 붙여넣는다. 취소하면 그대로 둔다. 이미지끼리는 가로 한 줄, 문서가 섞이면 세로 최대 2.5행을 보이고 나머지는 스크롤한다. 사진 축소본·문서 미리보기 생성이 늦거나 실패하면 파일 종류 아이콘을 쓰고 업로드와 전송은 미리보기를 기다리지 않는다.

크기·개수 한도를 넘으면 해당 파일만 거절하고 이유를 알린다. 칩에 업로드 중, 성공 시 크기, 실패 시 이유를 보인다. 진행 중이거나 실패한 칩이 있으면 전송을 막는다. ×로 해당 칩만 빼고 필요하면 다시 첨부한다. 뒤늦은 결과는 원래 주제에 남은 같은 칩에만 반영한다.

근거와 대상은 목록 `Terminal/Views/ComposerView.swift:162`, 아이콘 `Terminal/Views/ComposerView.swift:343`, 한도 `Terminal/Logic/AttachmentRules.swift:66`, 비동기 미리보기 `Terminal/Model/TerminalModel.swift:1439`다.

## 16 모델 선택 · AC-16 · T-16

16~18은 주제와 대상 프로필이 있을 때 연다. 항목 선택 시 해당 설정만 요청한다. 응답은 같은 주제·프로필에만 표시하고 답변 중 변경은 다음 차례부터라고 알린다. Esc로 취소하면 요청하지 않는다. 저장 실패 시 이전 값과 오류를 보이고 재선택을 허용한다.

모델 칩을 누르면 현재 모델과 검색 가능한 제공자별 목록을 연다. 검색 결과가 없으면 검색어를 지우고, 조회 실패 시 다시 열어 갱신한다. 서버가 적용하지 않은 선택에는 ‘미적용’을 붙인다.

근거와 대상은 모델 목록 `Terminal/Views/ComposerPickers.swift:84`, 설정 제출 `Terminal/Views/ComposerPickers.swift:307`, 저장 결과 `Terminal/Model/TerminalModel.swift:1283`이다.

## 17 추론 강도 · AC-17 · T-17

추론을 누르면 현재 강도와 low·medium·high·max의 설명을 보인다. 선택 후 서버가 반환한 값을 표시한다. 적용 여부가 거짓이면 ‘미적용’을 표시하고 다른 강도를 고를 수 있다. 근거와 대상은 강도 목록 `Terminal/Views/ComposerPickers.swift:117`과 표시 `Terminal/Views/ComposerPickers.swift:174`다.

## 18 권한 확인·선택 · AC-18 · T-18

권한을 누르면 현재 값과 모드별 명령·파일 수정 허용 범위를 보인다. 조회 실패 시 미확인으로 표시하고 다시 조회한다. 메뉴 열기와 창 전환만으로 권한을 바꾸지 않는다. 명시적으로 선택한 뒤에도 미적용이면 이를 표시한다. 근거와 대상은 권한 설명 `Terminal/Views/ComposerPickers.swift:143`과 표시 `Terminal/Views/ComposerPickers.swift:178`이다.

## 19 컨텍스트 사용량·상세·압축 · AC-19 · T-19

사용량을 누르면 주제·대상, 사용량과 비율, 추정 여부를 보인다. 누락값은 미확인으로 둔다. 대상이 없거나 답변·압축 중이면 압축을 막는다. ‘대화 압축’을 누르면 진행을 표시하고 같은 주제·대상의 결과로 갱신한다. 압축할 내용이 없으면 안내하고 오류 시 기존 표시를 유지해 재시도할 수 있다.

근거와 대상은 상세 `Terminal/Views/ComposerView.swift:367`, 압축 `Terminal/Model/TerminalModel.swift:1918`이다.

## 20 전송·중지 · AC-20 · T-20

수신자가 유효하고 공백 외 본문이 있으며 첨부가 모두 준비되면 전송 버튼이나 기본 Enter로 보낸다. 전송 중 중복 입력을 막고 성공한 초안만 정리한다. 실패 시 글·첨부와 오류를 남긴다. 본문·수신자·첨부·방식이 같은 재시도는 같은 `client_message_id`를 쓴다.

답변 중에는 중지를 보이고 보낼 내용이 있으면 대기·끼워 넣기 설정에 따라 전송도 허용한다. 중지는 현재 주제의 진행 중인 전달에만 요청하고 초안을 보존한다. 요청과 실제 종료를 구분하며 실패하면 오류를 알리고 다시 누를 수 있다.

근거와 대상은 전송 조건 `Terminal/Model/TerminalModel.swift:1323`, 재시도 `Terminal/Logic/ComposerDraft.swift:16`, 버튼 배치 `Terminal/Views/SharedComposer/SharedComposer.swift:64`, 중지 `Terminal/Model/TerminalModel.swift:1407`이다.
