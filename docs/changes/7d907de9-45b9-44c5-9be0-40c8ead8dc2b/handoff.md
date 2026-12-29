# 설계 인계: HEJO 오류 정리와 자료 백업 (작업 7d907de9)

상태: 계획 검증 1회차 지적을 반영함(`plan-review.md`). 작성 2026-12-27. 제품 파일은 바꾸지 않았다.

| 문서 | 내용 |
|---|---|
| `handoff.md`(이 문서) | 무엇을 고치는지, 수락 기준, 갈래와 파일, 저장소 밖의 일 |
| `decisions.md` | 어떻게 고치는지(구현 원본), 계약에서 바뀌는 곳, 먼저 확인할 것. 이 문서와 다르면 `decisions.md`가 맞다 |
| `findings.md` | 찾은 문제 88건과 근거 |
| `staff-tools.md` | 직원 도구(저장소 밖)를 고치는 계획. 이번 구현에 들어가지 않는다 |
| `plan-review.md` | 계획 검증 지적과 처분 |

## 0. 기준
- base_commit: 원격 main `97b0c4f813fc97de801607051869139762fb7987`(0.8.18). 시작할 때 원격 main이 바뀌었으면 바뀐 파일만 다시 견준다.
- 작업 폴더: 새 worktree.
- 사용자 결정(2026-12-27)
  - 찾은 HEJO 문제 63건을 모두 이번에 고친다. 빼려면 묻는다.
  - HEJO 자료는 SSD에 백업하고 iCloud로 옮긴다. 이것이 첫 번째다.
  - 고용은 전용 프로필(`hejo-hire`)을 지켜 기본 직원의 기억과 성격이 섞이지 않게 한다. 예약 화면의 실패 표시와 백업 실패 이유 표시(모든 맥)는 넣고, 아이폰 웹앱의 기다림 표시는 넣지 않는다.
  - 복잡할수록 오류가 심하다. 구조를 줄이고 한 벌로 합친다. 갈래 담당은 새 상태·필드·상수를 스스로 더하지 않는다.
  - 저장소 밖은 X1~X3을 고치고 X4는 읽기만 해 따로 계획한다. 고치기 전에 백업을 만들고, 갈라진 기록은 내용을 보인 뒤 합친다.
- 기록 읽기 허락(이 조사에만): 오류 종류·도구 이름·상태·시각·횟수만 센다. 구현과 시험은 임시 `HERMES_HOME`에서만 한다.
- 갈래 이름: `decisions.md`의 절 이름과 갈래가 다른 곳은 4절의 표로 잇는다.
- 위험도: 작업 전체를 **고위험**으로 다룬다. 이유와 갈래별 구분, 되돌리는 방법, 독립 최종 검증은 6절에 있다.

## 1. 고칠 것
### 이번에 줄인 것
처음 안은 문제마다 표시와 예외를 더해 커졌다. 같은 문제를 이미 있는 길로 모아 다시 짰다.

| 새로 만드는 것 | 처음 안 | 지금 |
|---|---|---|
| DB 열 | 4 | 0 |
| 응답·이벤트의 새 키 | 9 | 2 (`data_backup`, `unread_since`) |
| `meta`에 적는 값 | 3 | 1 (날짜 하나) |
| 계약 상수 | 14 | 2 |
| 새로 기대는 Hermes 표면 | 4 | 2 |
| 두 앱의 '확인 중'·'전하지 못함' 표시 | 있음 | 없음 |

지금 있는 코드도 함께 지운다: 재접속 횟수 세기, 재시작 때 답을 닫고 후속 답으로 잇던 갈래, 서버 시작의 작업 필드 여섯과 취소 블록 여섯, 전송 종류를 가르던 갈래 셋, 재요약이 조각마다 덮어쓰던 저장, 스크롤의 위치 비교.

### B. HEJO 자료 백업
`hejo.db`에 정기 백업이 없다. 사본 3개는 모두 업데이트 직전 것이고 같은 폴더에 있다. 외부 대화용 백업 장치(하루 한 벌, 7일, 암호화, iCloud에 올리고 다시 받아 대조)가 이미 있으므로 그 폴더와 코드를 그대로 쓰고 HEJO 자료를 꺼내는 부분만 더한다.
- 담는 것: 대화·주제·프로젝트·헤드 기억·아티팩트·예약·개발실 기록이 든 `hejo.db`, 가계부 원장, 헤드가 보관한 파일. 전에 지운 글과 알림 인증값의 흔적은 없앤 뒤 담는다.
- 담지 않는 것: `.env`와 로그인 설정, 서명 열쇠, 가계부 기기 인증, 금고 기기 목록, 앱 릴리스, 스킬 목록, 7일 뒤 지우는 첨부, 외부 대화(따로 백업됨), 프로젝트 작업 폴더, 직원의 Hermes 세션.
- SSD 하루 한 벌, 7일. iCloud는 서버 맥의 HEJO 앱이 암호화해 주간 2개, 월간 12개월.
- SSD는 이틀째 새 사본이 없으면, iCloud는 이틀 동안 확인이 없으면 '챙길 일'에 한 번 알린다.
- 되살리기는 `scripts/hermes/hejo-data.py restore`로 빈 폴더에만 한다.

사용자가 할 일(반영 뒤): 서버 맥에서 HEJO 앱을 최신판으로 올리고, '로그인할 때 HEJO 열기'를 켜고, 설정의 '암호화한 iCloud 복구본'에서 폴더와 복구 암호를 정한다. 암호는 맥이 아닌 곳에 적어 둔다. 잃으면 iCloud 사본을 풀 수 없다.

### 급한 것
| 번호 | 문제 | 고침 |
|---|---|---|
| S | 답이 나오는 중 위로 올리면 끌려 내려간다 [재현, 시제품 60회 중 33→0] | 실제 스크롤 뷰에서 '떠남'을 알고, 떠났으면 모든 내리기를 그만둔다 |
| D1 | 답하는 중 게이트웨이가 갑자기 꺼지면 그 대화가 막힌다 [재현] | 결과 모름 행을 풀고 이어 간다 |
| D2 | '지금 끼워 넣기'가 거절되면 글이 사라진다 [재현] | 거절이면 앞 답 뒤에 보내고, 모르면 실패와 다시 시도를 보인다 |
| D3·D5 | 접수 직후나 긴 작업 중 끊기면 실패로 보이고, 다시 시도하면 두 번 실행된다 [재현] | 같은 번호로 다시 찾아 이어 듣는다. 한도를 두지 않되 직원이나 대화가 지워졌으면 실패로 끝낸다 |
| D4·D9 | 재시작하면 줄 선 글과 돌던 답이 끊긴다 [재현] | 닫지 않고 두었다가 같은 말풍선에서 이어 듣는다 |
| D6 | 같은 '다시 시도'를 두 번 받아 두 번 실행한다 [재현] | 더 나중 전달이 살아 있으면 그것을 돌려준다 |
| D7 | 사용자가 멈추지 않았는데 '사용자가 중단했습니다'로 적힌다 [재현] | HEJO가 부른 중단이 아니면 실패로 닫는다 |
| D8 | 압축이 15초를 넘으면 실패로 보인다 [코드] | 압축만 11분까지 기다린다 |
| H1 | 12-21부터 헤드 기억 정리가 모두 실패(실패 288건, 모두 같은 코드) [확인] | 실패하면 그 자리에서 헤드 프로필로 한 번 더 한다 |
| H2 | 원인을 고쳐도 새 글이 없는 주제는 정리되지 않는다 [확인] | 켤 때와 하루 정리 뒤에 실패한 주제를 다시 넣는다 |
| H3 | 새로 고용한 직원이 답하지 못할 가능성이 크다 [코드] | 전용 프로필을 기본 직원에서 복제한 뒤 기억·성격·담당 전용 도구를 비운다. 기억 정리 프로필도 같은 방법으로 만든다. 준비하지 못하면 고용을 실패로 끝낸다 |
| H4 | 부탁한 알림이 약 1시간 장애로 사라진다 [재현] | 세 번 실패하면 적어 둔 내용을 '챙길 일'에 그대로 남긴다 |
| H5 | 정리가 밀리면 알림이 수십 분 늦는다 [재현] | 알림 확인을 정리와 뗀다 |
| H6 | Hermes에 닿지 못하면 쉬지 않고 다시 한다 [재현] | 5분 쉰다 |
| H7 | 재요약이 도중에 실패하면 요약이 앞부분만 남는다 [재현] | 다 끝난 뒤 한 번만 저장한다 |
| H8 | 하루 정리가 실패해도 끝난 것으로 적힌다 [확인: 6일 연속] | 성공했을 때만 시각을 적는다 |
| R1 | 웹 서비스를 켠 뒤 첫 요청에서 5~10초 멈춘다(84번 중 43번) [확인] | 게이트웨이가 준비된 뒤 뒤에서 한다 |
| R2 | 재시작 뒤 누가 접속하기 전까지 알림이 멈춘다 [재현] | 웹 서비스가 켜질 때 본체를 켠다 |
| R3 | 가계부 수신기가 포트를 못 잡으면 계속 꺼져 있다 [재현] | 5분마다 다시 연다 |
| C1 | 앱을 켠 순간 서버에 닿지 않으면 끊긴 채로 있다 [코드] | 뒤에서 1~30초 간격으로 다시 연결한다 |
| C2 | 새 로그인 쿠키를 저장하지 않는다(5.5일에 갱신 148,255회) [확인] | 전송 한 곳에서 싣고 받고 저장한다 |
| C3 | 다시 연결하면 쓰던 글이 사라진다 [코드] | 같은 서버의 같은 자료면 지킨다 |
| C4 | 헤드를 한 번 못 읽으면 금고 승인과 통화가 막힌다 [코드] | 뒤에서 C1과 같은 간격(1~30초)으로 다시 읽는다 |
| C5 | 입력창 설정 실패가 안 보이고 허용이 틀리게 보인다 [코드] | 가벼운 창의 표시를 함께 쓴다. 모르면 '미확인' |
| U1 | 카드 입력 허용의 허용·거절이 전송되지 않는다 [코드] | 카드가 사라질 때 취소하던 코드를 지운다 |
| U2 | 자동 업데이트가 통화나 쓰던 글을 끊는다 [코드] | 통화·새 주제·아티팩트·개발실 글을 함께 본다 |
| U3 | 보관한 주제가 최근 50개만 보인다 [재현] | 끝까지 읽는다 |
| O1 | 개발실에서 다시 보내면 지시가 두 번 간다 [코드] | 입력칸마다 답을 못 받은 요청 하나를 그대로 다시 보낸다 |
| O2 | 보관된 작업 때문에 5초마다 Paseo에 접속한다 [확인] | 조회 조건 하나를 더한다 |
| W1 | 보안 화면에 64자까지만 들어간다 [코드] | 2,000자와 줄바꿈을 받는다 |
| I1 | 끊긴 설치가 깨진 채 성공으로 끝난다 [재현] | 다 만든 뒤 바꿔 끼우고, 깨진 사본은 다시 설치한다 |
| I2 | 게이트웨이가 옛 플러그인으로 돈다 [코드] | 설치가 게이트웨이까지 다시 켜야 끝난다 |
| F | 헤드가 만든 파일이 대화에 붙지 않는다(13개, 대부분 관제실) [확인] | 헤드 저장소에 넣은 파일을 번호로 붙인다. 일반 프로젝트는 파일 안내 한 줄을 고친다 |

드문 것 29건은 `decisions.md`의 각 갈래에 조사 번호로 적었다.

### 달라지는 모습 (사용자가 알아야 할 것)
- 새 직원은 기본 직원의 모델·도구 연결·스킬을 갖고 시작한다. 기억과 성격은 비어 있다. 전용 원본을 준비하지 못하면 고용이 실패하고 까닭이 보인다(지금은 기본 직원을 그대로 복제한다).
- 설정에 HEJO 자료의 마지막 백업 날짜, iCloud 날짜, 안 되는 까닭이 모든 맥에서 보인다. 예약 결과를 30분 넘게 못 가져오면 예약 화면의 확인할 일에도 보인다.
- 서버를 다시 켠 뒤 이어지는 답은 글이 조금씩 늘지 않고 끝날 때 한 번에 나온다. 떠 있던 허락 카드는 새로 뜬다.
- Hermes가 오래 꺼져 있으면 그동안 '답하는 중'이다. 중단을 누르면 멈춘다. 그 사이 직원이 지워졌으면 실패로 끝난다.
- 줄 서 있던 글은 서버가 며칠 뒤 켜져도 그때 보내진다.
- 업데이트한 뒤 직원별 기기 허용을 한 번 다시 켜야 한다. 그 뒤로는 다시 로그인해도 꺼지지 않는다.
- 같은 서버에 다른 아이디로 로그인해도 쓰던 글이 남는다(Hermes는 모든 로그인을 한 소유자로 본다).
- 설치 명령이 게이트웨이도 다시 켠다. 직원이 답하는 중이면 묻는다.
- 정해진 글의 알림 제목은 지금 있는 '답이 끝났어요'다.
- 서버 맥에서 HEJO 앱을 이틀 넘게 꺼 두면 iCloud 백업이 멈췄다는 알림이 한 번 온다.
- 백업 폴더(`recall`)의 권한을 손으로 바꾸면 외부 대화와 HEJO 백업이 함께 멈춘다. 이틀째에 알림이 온다.

## 2. 계약
`decisions.md` 2절. 시작 승인이 그 문구 변경의 승인이다.

## 3. 수락 기준
'증거'는 규칙의 증거 수준 번호다(1 소스·빌드, 2 대역 통합, 3 실제 창·실제 스크립트·임시 Hermes 같은 실제 실행, 4 실물). '3 → 4'는 반영 전에 3까지, 반영한 뒤 4까지 본다는 뜻이다. 반영 뒤가 없는 것은 일부러 SSD를 빼거나 Hermes를 끊거나 카드를 만들어야 볼 수 있어 실물로는 보지 않는다. 시험의 자세한 모양은 `decisions.md`의 각 절, '항목별로 더할 시험', '갈래를 가로지르는 시험'(공용 커밋 4)에 있다.

| AC | 조건 | 증거 |
|---|---|---|
| B-01 | 폴더가 없는 첫 실행부터 하루 한 벌만 생기고 다시 켜도 늘지 않는다. 7일 지난 자동본만 지우고, 새 사본을 확인하지 못하면 하나도 지우지 않는다. 외부 대화를 승인하지 않았거나 그 저장소가 깨져도 백업된다. 백업 중에 헤드에게 보낸 글이 바로 시작된다 | 2 → 4 |
| B-02 | 볼륨이 없거나 다르면 어디에도 쓰지 않고 설정에 까닭이 보인다. 이틀째면 한 번만 알리고 다시 켜도 늘지 않는다. 설정한 적이 없으면 아무것도 하지 않는다 | 2 |
| B-03 | 빈 폴더에 되살리면 프로젝트·주제·메시지·헤드 기억·헤드 파일·원장이 같다(`db_epoch` 제외). 전에 지운 글과 인증값을 바이트로 찾아도 없다. 되살린 서버를 켜면 '답하는 중'에 머무는 글이 없고 그날 작업이 다시 돌지 않는다 | 3 → 4 |
| B-04 | 틀린 암호와 손상은 거절한다. 다시 받아 대조하기 전에는 옛 iCloud 사본을 지우지 않는다. 앱이 만든 암호 파일을 스크립트가 푼다. 두 자료가 서로의 복원 길로 들어가지 않는다 | 3 → 4 |
| S-01 | 올리기 60회, 휠 48회 모두 0회. 고치기 전 코드에서는 실패한다 | 3 → 4 |
| S-02 | 올린 뒤 글이 더 와도 자리 변화 1pt 이하. 맨 아래로 돌아오면 따라간다. 내 글·새 대기 카드·'맨 아래' 버튼은 맨 아래로 간다 | 3 → 4 |
| S-03 | 화면 동작을 보는 기존 시험은 기대값을 바꾸지 않는다(지우는 두 함수만 부르던 시험 하나는 옮긴다) | 3 |
| D-01 | D1~D9의 시험이 고치기 전에 실패하고 고친 뒤 통과한다. 사용자가 누르지 않은 중단은 지연으로 보이고 다시 시도할 수 있다. 다시 시도가 성공하면 주제의 지연 표시가 사라진다. 압축은 서버가 660초(바깥 705초), 앱이 720초까지 기다린다(값으로 확인). 맡긴 일이 재시작을 지나도 헤드가 진짜 결과로 한 번 보고한다 | 2. 재시작 뒤 이어 듣기는 3(호환 검사 0단계와 F9) → 4 |
| D-02 | 어떤 순서에서도 같은 글이 Hermes에서 두 번 실행되지 않는다. 전달 번호가 바뀌어도 같은 글·같은 직원으로 세고, 접수가 늦게 도착하거나 내용이 달라진 경우도 본다. 사용자가 직접 다시 보낸 것은 뺀다 | 2(모든 순서). 같은 번호의 재접수와 다른 내용의 거절은 3(호환 검사 0단계) |
| D-03 | 닿지 않거나 응답이 늦는 동안에도 중단이 바로 된다. '답하는 중'에서 빠져나올 수 없는 글이 없다. 직원이나 대화가 지워졌으면 실패로 닫히고 다음 글이 풀린다 | 2 |
| H-01 | 전용 프로필이 실패하면 같은 물음이 헤드 프로필에서 완료되고 사유가 보인다 | 2 → 4 |
| H-02 | 밀린 주제가 한 번씩 정리된다. 읽지 않기로 한 옛 대화와 고객 대화는 들어가지 않는다 | 2 → 4 |
| H-03 | 임시 Hermes에서 고용한 직원이 답하고, 기본 직원에 넣어 둔 기억·성격·헤드 도구가 새 직원에게 없다. 호환 검사의 '직원 기본 모델' 저장이 통과한다. 비우기는 두 전용 이름이 아니면 거절하고, 비운 뒤에도 기본 직원의 기억·성격 파일은 글자까지 그대로다. 원본을 준비하지 못하면 고용이 실패하고 아무것도 만들지 않는다 | 3 → 4 |
| H-04 | H4~H8의 재현을 시험으로 옮긴다. 정리 30건 중에도 알림 확인이 제때다. 정해진 글은 한 번 남고 알림도 한 번이다. 조용한 시간에는 끝난 뒤 온다 | 2 |
| R-01 | 등록이 10초 걸려도 다른 요청이 바로 답한다. 웹 서비스를 켜면 요청 없이도 배경 작업이 돈다(호환 검사 포함). 게이트웨이가 시작하는 것만으로는 본체가 켜지지 않는다. 켜기가 실패해도 웹 서비스는 뜨고 다음 요청이 다시 켠다 | 3 → 4 |
| R-02 | 가계부 수신기가 포트를 못 잡아도 포트가 비면 다음 주기에 열린다. 열려 있으면 다시 열지 않는다. 끌 때는 가계부 작업이 멈춘 뒤 닫힌다 | 2 |
| C-01 | 처음 연결이 실패한 뒤 서버가 살아나면 손대지 않아도 연결되고 쓰던 글이 남는다 | 2 |
| C-02 | 새 쿠키가 저장돼 모든 요청에 쓰인다. 삭제 쿠키나 늦은 응답으로 바뀌지 않는다. 다시 로그인해도 기기 허용이 남는다 | 2 → 4 |
| C-03 | 같은 서버면 채팅·새 주제 카드·개발실의 글과 보던 자리가 남는다. 다른 서버이거나 연결을 해제하면 남지 않는다 | 3 |
| C-04 | 헤드의 첫 읽기가 실패해도(처음 연결과 다시 연결 모두) 다시 읽혀 금고 승인과 통화가 열린다. 로그인·권한 문제면 되풀이하지 않고, 연결이 바뀌면 옛 되풀이가 멈춘다 | 2 |
| C-05 | 입력창 설정을 읽지 못하면 전체 창에서도 '미확인'과 [다시 읽기]가 보이고 Shift-Tab이 아무것도 보내지 않는다. 다시 읽히면 실제 값이 보이고 Shift-Tab이 한 번 보낸다 | 3 |
| U-01 | 실제 뷰에서 [허용]·[거절]이 한 번 전송된다. 통화 중이거나 새 주제·개발실·아티팩트에 보내지 않은 글이 있으면 조용한 업데이트를 하지 않고, 직접 누르면 한 번 묻는다. 51번째 보관 주제가 보인다 | 3 |
| F-01 | 관제실에서 헤드가 만든 PDF가 답에 붙는다. 작업 폴더가 있는 프로젝트의 파일은 지금과 같다 | 2 → 4 |
| O-01 | 응답을 잃고 다시 보내도 지시가 한 번 간다. 새 지시가 옛 요청으로 먹히지 않는다. 보관된 작업만 있으면 접속하지 않는다 | 2 → 4 |
| W-01 | 65자 이상과 줄바꿈이 그대로 간다. 2,001자는 이유를 보이고 글이 남는다(브라우저 시험 포함) | 3 → 4 |
| I-01 | 끊긴 설치를 다시 돌리면 고쳐진다. 게이트웨이를 다시 켜지 못하면 설치와 게시가 실패로 끝난다. 설치하고 다시 켠 뒤에는 게시 검사가 통과한다. 옛 커밋을 주면 본체와 직원 사본이 모두 그 커밋이 된다 | 3 → 4 |
| E-01 | 예약 결과를 30분 넘게 못 읽으면 대화 안내가 한 번 오고 예약 화면에 까닭이 보인다. 다시 읽히면 사라진다 | 2 |
| N-01 | 드문 것마다 시험이 하나 이상 있거나 시험할 수 없는 이유가 결과에 적힌다 | 2 |
| X-01 | 이번 변경이 더하는 DB 열이 0, 응답 키가 2이고 고용의 `fallback_reason`이 없어진다. 계획에 없는 새 상태·상수·예외 규칙이 없다. 지우기로 한 코드가 실제로 지워졌다 | 1 |
| Z-01 | 서버 반영 뒤 하루: 정리의 새 실패 0, 밀린 주제 0, 로그인 갱신이 기기마다 하루 20번 이하, 5초 넘는 멈춤 0, SSD에 자동 백업 한 벌. 반영과 이 수를 세는 것은 그때 따로 승인받는다 | 4 |

## 4. 갈래와 파일
통합 담당이 0단계 확인(`decisions.md` 3절)을 마치고 공용 커밋을 먼저 넣으면 갈래가 거기서 갈라진다. 갈래끼리 파일이 겹치지 않는다. 통합 담당이 공용 커밋에서 한 번 손대고 갈래에 넘기는 파일은 `engine.py`(DENG)와 `head/test_worker.py`(H) 둘이다. 병렬 갈래: 있음. 갈래는 22개이고 T만 H를 기다린다. 21개를 동시에 시작할 수 있고 가장 긴 선행 사슬은 H → T다.

| `decisions.md`의 절 | 갈래 |
|---|---|
| B 백업 | BSRV(서버·되살리기), BMAC(맥 앱) |
| D 글 전달 | DLINK(Hermes 연결), DENG(엔진), 압축 시간의 맥 쪽은 CNET, 웹 쪽은 W |
| H 헤드 | H(정리 작업·알림·안내), HCON(재요약·하루 정리), HMAC(맥 화면), HIRE(H3 고용) |
| C 맥 연결 | CNET(전송·쿠키·기기·보관 목록), CTERM(다시 연결·입력창) |
| O 개발실 등 | ODEV(서버), OMAC(맥 개발실), UPD(카드 허용·업데이트) |
| F 파일 | 서버는 공용 커밋, 헤드 안내는 H, 파일 안내는 G |
| S, R, V, W, I, E, T, G, Q | 같은 이름 |

<!-- branches:start -->
경로 줄임: `앱시험/`=`apps/macos/HejoApp/Tests/HejoAppTests/`, `앱/`=`apps/macos/HejoApp/Sources/HejoApp/`, `Core/`=`apps/macos/HejoCore/Sources/HejoCore/`, `Core시험/`=`apps/macos/HejoCore/Tests/HejoCoreTests/`, `웹앱/`=`plugin/dashboard/webapp/`, `플러그인/`=`plugin/hejo_app/`, `시험/`=`plugin/tests/`. (새)는 새로 만드는 파일이다.

| 갈래 | 어려움 | 선행 | 파일 | 시험 |
|---|---|---|---|---|
| 통합 담당 | 높음 | 맨 먼저 | `docs/api-contract.md`, `docs/ARCHITECTURE.md`, `CHANGELOG.md`, `AGENTS.md`, `plugin/README.md`, `docs/api-examples/hermes/ws-prompt-resolve-unknown.json`(새), `플러그인/hermes_surface.json`, `플러그인/runner.py`, `플러그인/ids.py`, `플러그인/artifacts/files.py`, `플러그인/head/files.py`, `scripts/hermes/check-compat.sh`, `scripts/hermes/check_compat.py`, `Core/Models/AgentModels.swift`, `앱/Settings/Services/SettingsServerAPI.swift` | `시험/fake_gateway.py`, `시험/fake_hermes.py`, `시험/test_hermes_boundary.py`, `시험/test_artifact_files.py`, `시험/test_artifact_integration.py`, `시험/head/test_files.py`, `시험/test_delivery_restart.py`(새), `시험/test_data_restore_integration.py`(새), `scripts/hermes/test-check-compat.sh`, `Core시험/ContractExampleTests.swift`, `Core시험/ModelAndReducerTests.swift` |
| BSRV HEJO 자료 백업과 되살리기(서버) | 높음 | 없음 | `플러그인/data_backup.py`(새), `플러그인/head/recall_backup.py`, `플러그인/head/recall_service.py`, `플러그인/head/recall_sync.py`, `플러그인/head/recall_volume.py`, `scripts/hermes/hejo-data.py`(새) | `시험/test_data_backup.py`(새), `시험/fixtures/hejo-data-sample.hejo`(새), `시험/head/test_recall_backup.py`, `시험/head/test_recall_sync.py`, `시험/head/test_recall_integration.py`, `시험/head/test_recall_volume.py` |
| BMAC HEJO 자료의 iCloud와 설정 화면(맥) | 보통 | 없음 | `앱/RecallBackup/RecallArchive.swift`, `앱/RecallBackup/RecallFolders.swift`, `앱/RecallBackup/RecallCloudView.swift`, `앱/RecallUI/RecallView.swift`, `Core/Models/RecallModels.swift` | `앱시험/RecallBackup/RecallCloudTests.swift`, `앱시험/RecallUI/RecallScreenTests.swift` |
| S 채팅 스크롤 | 높음 | 없음 | `앱/Terminal/Views/ChatView.swift`, `앱/Terminal/Logic/MessageScrollPolicy.swift`, `앱/Terminal/Logic/ListFollow.swift`(새) | `앱시험/Terminal/MessageListScrollTests.swift`, `앱시험/Terminal/MessageFollowScrollTests.swift`, `앱시험/Terminal/OwnMessageScrollTests.swift`, `앱시험/Terminal/LatestMessageFlowTests.swift`, `앱시험/Terminal/AnswerRevealWindowTests.swift`, `앱시험/Terminal/ListFollowTests.swift`(새) |
| DLINK 글 전달: Hermes 연결 | 높음 | 없음 | `플러그인/adapter.py`, `플러그인/hermes_gateway.py`, `플러그인/auto_turns.py` | `시험/test_turn_recovery.py`, `시험/test_turn_admission.py`, `시험/test_joined_turns.py`, `시험/test_auto_turns.py`, `시험/test_gateway_reconnect.py`, `시험/test_gateway_watch.py`, `시험/test_hermes_gateway.py`, `시험/test_vault_integration.py`, `시험/head/test_vault_report.py` |
| DENG 글 전달: 엔진 | 높음 | 없음 | `플러그인/engine.py`, `플러그인/service.py`, `플러그인/status.py`, `플러그인/topic_title.py`, `플러그인/format_guide.py`, `scripts/hermes/compat_follow_up.py` | `시험/harness.py`, `시험/test_recovery.py`, `시험/test_follow_up.py`, `시험/test_follow_up_recovery.py`, `시험/test_follow_up_artifacts.py`, `시험/test_attachment_delivery.py`, `시험/test_stage6_send.py`, `시험/test_stage6_activities.py`, `시험/test_search_attachments.py`, `시험/test_ac5_delivery.py`, `시험/test_status.py`, `시험/test_hv12_topic_title.py`, `시험/test_agent_format_guide.py`, `시험/test_stage10_format.py`, `시험/test_head_dev_integration.py`, `시험/head/test_acceptance_delegation.py`, `시험/head/test_waiting_on.py`, `시험/head/test_report_after_answer.py`, `scripts/hermes/test_follow_up_compat.py` |
| H 헤드 정리 작업과 알림 | 높음 | 없음 | `플러그인/constants.py`, `플러그인/context_attach.py`, `플러그인/head/__init__.py`, `플러그인/head/worker.py`, `플러그인/head/memory_store.py`, `플러그인/head/remind.py`, `플러그인/head/types.py`, `플러그인/head/recall.py` | `시험/head/test_worker.py`, `시험/head/test_memory_store.py`, `시험/head/test_remind.py`, `시험/head/test_reminder_store.py`, `시험/head/test_acceptance_proactive.py`, `시험/head/test_acceptance_head.py`, `시험/head/test_recall.py`, `시험/head/test_tool_dev.py` |
| HCON 헤드 재요약과 하루 정리 | 보통 | 없음 | `플러그인/head/consolidate.py`, `플러그인/head/summarizer.py`, `플러그인/head/api_ops.py` | `시험/head/test_consolidate.py`, `시험/head/test_summarizer.py`, `시험/head/test_api_ops.py` |
| HMAC 헤드 상태와 고용 안내(맥) | 낮음 | 없음 | `앱/Settings/Model/ControlRoomSettingsModel.swift`, `앱/Settings/Views/AgentTabViews.swift`, `앱/Terminal/Views/HeadMemory/HeadMemoryModel.swift` | `앱시험/Settings/ControlRoomSettingsTests.swift`, `앱시험/Terminal/HeadMemoryModelTests.swift` |
| HIRE 새 직원 고용 | 보통 | 없음 | `플러그인/hire_template.py`, `플러그인/hermes_admin.py`, `scripts/hermes/compat_devroom.py` | `시험/test_hire_template.py`, `시험/test_internal_profiles.py`, `시험/test_ac7_hire.py`, `시험/test_hermes_admin.py`, `시험/test_agent_grants.py` |
| R 서버 시작 | 높음 | 없음 | `플러그인/runtime.py`, `플러그인/api.py`, `플러그인/finance.py`, `플러그인/running_record.py`, `plugin/dashboard/plugin_api.py`, `plugin/plugin.yaml` | `시험/test_running_record.py`, `시험/test_stage9_register_backfill.py`, `시험/test_plugin_layout.py`, `시험/test_finance_integration.py`, `시험/test_tools_two_process.py`, `시험/head/test_head_toolset_keep.py`, `시험/head/test_secure_input_guidance.py` |
| CNET 맥 연결: 전송·쿠키·기기 | 높음 | 없음 | `Core/Network/SessionTransport.swift`(새), `Core/Network/HTTPTransport.swift`, `Core/Network/HTTPCore.swift`, `Core/Network/HermesClient.swift`, `Core/Network/PluginClient.swift`, `Core/Network/Device/DeviceClient.swift`, `Core/Network/VaultClient.swift`, `Core/Network/SecureInput.swift`, `Core/Network/RecallClient.swift`, `Core/Connection/HejoConnector.swift`, `앱/Device/Integration/DeviceCoordinator.swift`, `앱/App/SettingsAdapters.swift`, `앱/App/AppDelegate.swift`, `앱/Settings/Model/ConnectionSettingsModel.swift` | `Core시험/SessionTransportTests.swift`(새), `Core시험/ConnectionTests.swift`, `Core시험/Device/DeviceClientTests.swift`, `Core시험/VaultClientTests.swift`, `Core시험/SecureInputTests.swift`, `Core시험/RecallClientTests.swift`, `Core시험/SSEParserTests.swift`, `Core시험/ActivityAndAttachmentTests.swift`, `앱시험/Device/Integration/DeviceCoordinatorTests.swift`, `앱시험/Settings/ConnectionSettingsViewTests.swift`, `앱시험/App/AppAdaptersTests.swift` |
| CTERM 맥 연결: 다시 연결과 입력창 | 높음 | 없음 | `앱/Terminal/Model/TerminalModel.swift`, `앱/Terminal/Views/ComposerView.swift`, `앱/Terminal/Views/ComposerPickers.swift` | `앱시험/Terminal/TerminalModeIntegrationTests.swift`, `앱시험/Terminal/PendingDeliveryTests.swift`, `앱시험/Terminal/LightComposerTests.swift`, `앱시험/Terminal/ChatSettingsEffectTests.swift`, `앱시험/Terminal/HeadDevRoomsTests.swift`, `앱시험/Terminal/Support/TerminalHarness.swift`, `앱시험/Terminal/CardHoldingFlowTests.swift`, `앱시험/Terminal/RunwayDirectorTests.swift`, `앱시험/Terminal/ControlInventoryMessageTests.swift` |
| ODEV 개발실 서버 | 낮음 | 없음 | `플러그인/studio/development/jobs.py`, `플러그인/studio/development/basesync.py`, `플러그인/studio/service.py` | `시험/studio/test_development_archive_tabs.py`, `시험/studio/test_development.py`, `시험/studio/test_basesync.py`, `시험/studio/test_head_link.py` |
| OMAC 개발실 보내기(맥) | 보통 | 없음 | `앱/Studio/Workspace/StudioWorkspaceModel.swift`, `앱/Studio/Workspace/SettingsStudioSessionClient.swift`, `앱/Studio/Shared/DevelopmentContracts.swift` | `앱시험/Studio/Workspace/StudioWorkspaceModelTests.swift`, `앱시험/Studio/Workspace/StudioWorkspaceTabTests.swift`, `앱시험/Studio/Workspace/StudioPhotoTests.swift`, `앱시험/Studio/Workspace/StudioWorkspaceFakes.swift` |
| UPD 카드 허용과 자동 업데이트 | 보통 | 없음 | `앱/Vault/Approval/VaultConsentCard.swift`, `앱/Update/AppUpdaterWiring.swift`, `앱/Update/AppUpdater.swift`, `앱/App/TopicDeletionNotice.swift` | `앱시험/VaultApprovalTests.swift`, `앱시험/Update/UpdateLogicTests.swift`, `앱시험/Update/AppUpdaterTests.swift` |
| V 맥 설정·아티팩트 | 낮음 | 없음 | `앱/Terminal/Artifacts/Model/ArtifactLibrary.swift`, `앱/Terminal/Artifacts/Model/ArtifactLibrary+Actions.swift`, `앱/Terminal/Artifacts/Pick/ArtifactPick.swift`, `앱/Terminal/Artifacts/Pick/ArtifactDialogs.swift`, `앱/Settings/Logic/SettingsRules.swift`, `앱/Terminal/Views/LightHeader/LightTopicList.swift`, `앱/Terminal/Logic/LightTopicSummary.swift`, `앱/Skills/Model/SkillMarketModel+Detail.swift` | `앱시험/Artifacts/Model/ArtifactLibraryListTests.swift`, `앱시험/Artifacts/Model/ArtifactLibraryActionTests.swift`, `앱시험/Artifacts/Pick/ArtifactPickTests.swift`, `앱시험/Artifacts/Pick/ArtifactDialogsTests.swift`, `앱시험/Artifacts/Integration/ArtifactFixtureModel.swift`, `앱시험/Settings/SettingsEffectTests.swift`, `앱시험/Terminal/LightHeaderTests.swift`, `앱시험/Skills/Model/SkillMarketButtonTests.swift` |
| W 아이폰 웹앱 | 보통 | 없음 | `웹앱/js/securescreen.js`, `웹앱/js/views/securescreen.js`, `웹앱/css/securescreen.css`, `웹앱/js/session.js`, `웹앱/js/main.js`, `웹앱/js/contract.js`, `플러그인/push/__init__.py`, `플러그인/push/book.py` | `시험/webapp/securescreen.test.mjs`, `시험/webapp/session.test.mjs`, `시험/webapp/api.test.mjs`, `시험/test_webapp_light.py`, `시험/test_push.py` |
| I 설치·게시 스크립트 | 보통 | 없음 | `scripts/hermes/install.sh`, `scripts/hermes/gate.sh`, `scripts/hermes/rollback.sh`, `scripts/hermes/README.md`, `scripts/package/publish-app.sh`, `scripts/package/README.md`, `scripts/webapp/README.md` | `scripts/hermes/test-install.sh`, `scripts/hermes/test-service-race.sh`, `scripts/package/test_publish_release.py`, `시험/test_publish_script.py`, `시험/test_vault_staff_install.py` |
| E 예약 | 낮음 | 없음 | `플러그인/schedules/results.py`, `플러그인/schedules/maker.py`, `플러그인/schedules/api.py`, `플러그인/head_schedule.py`, `docs/api-examples/plugin/schedules-list-ok.json`, `Core/Models/ScheduleModels.swift`, `앱/Schedule/Logic/ScheduleStatus.swift` | `시험/test_contract_examples.py`, `시험/schedules/test_results.py`, `시험/schedules/test_maker.py`, `시험/schedules/test_api.py`, `시험/head/test_tool_schedule.py`, `Core시험/ScheduleLinkClientTests.swift`, `앱시험/Schedule/Logic/ScheduleStatusTests.swift` |
| T 문자 끊김 안내 | 낮음 | H | `플러그인/sms/watch.py`, `플러그인/sms/desk.py` | `시험/sms/test_watch.py`, `시험/sms/test_integration.py` |
| G 가계부와 파일 안내 | 낮음 | 없음 | `플러그인/finance_inbox.py`, `플러그인/finance_lead.py`, `플러그인/head/claude_api.py`, `플러그인/artifacts/guide.py` | `시험/test_finance_inbox.py`, `시험/test_finance_lead.py`, `시험/head/test_claude_api.py`, `시험/test_artifact_guide.py` |
| Q 시험만 고치기 | 낮음 | 없음 | 없음 | `시험/test_vault_staff_tool.py`, `scripts/hermes/test_vault_compat.py`, `앱시험/Voice/Call/VoiceCallBench.swift`, `앱시험/Voice/VoiceWiringTests.swift` |
<!-- branches:end -->

시험: 바뀐 부분의 앱 시험(`scripts/test-app.sh --filter`), 플러그인 전체와 HejoCore(공용 시험 도구), 웹앱 브라우저 시험, `scripts/hermes/test-install.sh`, 호환 검사, `check-private.sh`, `check-examples.py`. 앱 전체 시험은 릴리스 뒤에 단독으로 돌린다.

합치는 순서: 0단계 확인(`decisions.md` 3절. 하나라도 아니면 D를 멈추고 그 부분의 계획을 다시 낸다) → 공용 커밋 → BSRV·BMAC → DLINK·DENG(연달아) → 나머지 → T → 마무리(`decisions.md`의 공용 커밋 3번). 갈래를 가로지르는 시험은 공용 커밋 4번의 때에 돌린다.

반영 순서(각각 사용자 승인): (1) 지금 하던 대로 업데이트 직전 사본을 만들고 SSD에도 한 벌 복사한다. (2) 진행 중인 답이 없을 때 설치 → `service.sh restart` → 게시. 서비스에 볼륨 환경 값 둘이 있는지 본다. (3) 첫 자동 백업이 생기는지 보고 빈 폴더에 되살려 확인한다. (4) 이미 있는 아침 8시 예약의 글을 한 번 고친다(db-4). (5) 서버 맥의 앱에서 iCloud를 켠다. (6) 예전 방식으로 만든 `hejo-memory`와 `hejo-hire`가 있으면 한 번 지워 새 방식으로 다시 만들어지게 한다. 정리 대화 기록과 고용 원본만 들어 있고 헤드 기억은 `hejo.db`에 있다. (7) 앱을 닫은 채 서비스를 다시 켜 요청 없이 본체가 켜지는지 본다(`decisions.md` 3절).

## 5. 실행 방법
- **작업 폴더.** 통합 담당이 통합용 worktree 하나를 만들고, 공용 커밋을 넣은 뒤 갈래마다 worktree를 하나씩 만들어 배정한다(한 폴더에서 함께 고치면 고치다 만 다른 갈래의 파일 때문에 빌드와 시험이 깨진다). 하위 에이전트는 배정된 폴더에서 담당 파일만 고치고 커밋·푸시·새 폴더 만들기를 하지 않는다. 통합 담당이 바뀐 파일을 담당 목록과 견준 뒤 갈래마다 한 커밋으로 통합 폴더에 옮긴다. 주 작업 폴더(main)에서는 커밋하거나 브랜치를 바꾸지 않는다.
- **플러그인·HejoCore 시험.** 갈래는 자기 시험 파일만 임시 `HERMES_HOME`에서 돌린다. 전체는 통합 폴더에서 `bash scripts/test-plugin.sh`와 HejoCore 명령을 공용 시험 도구로 한 번 돌린다.
- **앱 빌드와 시험.** 앱을 고치는 갈래가 10개(BMAC, S, HMAC, CNET, CTERM, OMAC, UPD, V, E, Q)다. 빌드 확인은 화면을 쓰지 않으므로 시험용 맥북에서 한다(공용 도구로 `swift build --build-tests`. 실제로 재니 처음부터 82초, 전체 103초). 창을 띄우는 앱 시험은 이 컴퓨터에서만, `/usr/bin/lockf`로 잠가 한 번에 하나씩 `bash scripts/test-app.sh --filter …`로 돌린다. 스크롤 타이밍 시험(S-01·S-02)은 다른 빌드가 모두 끝난 뒤 통합 폴더에서 혼자 돌린다. 앱 전체 시험은 릴리스 뒤에 단독으로 한다.
- **공간과 부하.** 이 컴퓨터는 운영 서버다. 앱 빌드 결과 한 벌이 2~2.6GB이므로 갈래를 합치면 그 갈래의 `.build`를 바로 지우고(통합 담당이 만든 폴더만), 빈 공간이 25GB 아래면 새 앱 빌드를 시작하지 않는다(계획할 때 73GB). 무거운 시험 둘을 함께 돌리지 않는다.
- **계약 커밋.** `contract:` 커밋에는 계약과 예시만 넣는다. 코드와 시험은 바로 다음 커밋이다. 모두 통합 담당이 만든다.

## 6. 위험도와 되돌리기
### 위험도
| 구분 | 갈래 | 이유 |
|---|---|---|
| 고위험 | BSRV, BMAC | 대화가 든 사본을 만들고 옛 사본을 지운다(개인정보, 데이터 삭제) |
| 고위험 | 공용 커밋, DLINK, DENG | 글의 상태와 실행 횟수, 재시작·끊김의 순서(데이터 무결성, 동시성) |
| 고위험 | H, HCON | 헤드 기억을 다시 적는다(데이터 무결성) |
| 고위험 | HIRE | 프로필의 기억을 지우는 명령을 부른다(데이터 삭제) |
| 고위험 | CNET, CTERM | 로그인 쿠키와 기기 허용, 쓰던 글이 다른 서버로 새지 않는 것(인증, 개인정보) |
| 고위험 | R | 시작·종료 순서(동시성) |
| 고위험 | UPD | 카드 입력을 허용하는 단추(권한) |
| 고위험 | G의 head-10 | 가계부 결제를 다시 적는다(데이터 무결성) |
| 일반 | S, HMAC, ODEV, OMAC, V, W, I, E, T, G의 나머지, Q | 화면, 안내, 설치 명령, 시험 |

### 독립 최종 검증
이 대화의 점검은 자체 점검이고 구현 전의 계획 검증은 최종 검증을 대신하지 않는다. 통합·점검·커밋을 마친 뒤, 푸시 승인을 요청하기 **전에** 구현에 참여하지 않은 다른 제품 모델의 읽기 전용 검토 세션 하나를 통합 폴더에 띄워 고위험 갈래를 한 번 검토받는다. 검토한 커밋, 지적, 처분을 이 폴더의 `verdict.md`에 적어 연결한다. 차단 지적은 모아서 한 번에 고친다. 아주 드문 경합처럼 고치는 비용이 큰 것은 비용과 함께 선택지로 여쭙는다. 검토 세션을 띄울 수 없거나 증거를 연결하지 못하면 '부분 완료 · 독립 검증 없음'으로 보고한다.

### 되돌리기
되돌릴 커밋은 `97b0c4f813fc97de801607051869139762fb7987`(0.8.18)이다. DB 구조가 그대로라 **DB는 되돌리지 않는다**(업데이트 직전 사본은 DB가 깨졌을 때만 쓴다). 문제가 난 쪽만 되돌린다. 각각 사용자 승인을 받는다.

되돌리기를 여쭙는 때(하나라도 보이면):
- 같은 글이 두 번 실행됐다.
- 중단을 눌러도 '답하는 중'에서 빠져나오지 않거나, Hermes 기록에는 끝난 답이 HEJO에서 계속 답하는 중이다.
- 두 전용 이름이 아닌 프로필의 기억이 지워졌거나, 새 직원에게 기본 직원의 기억이 보인다.
- 백업 사본에서 인증값이나 지운 글이 나온다.
- 웹 서비스가 뜨지 않거나, 글 전달 실패가 전날보다 뚜렷이 늘었다.
- 맥 앱의 로그인이 되풀이해서 풀린다(앱만 되돌린다).

서버:
1. 조용한 시간(밤 10시~아침 8시)을 피한다. 답하는 중이거나 줄 선 글이 0건이 되기를 기다리거나 중단한다.
2. 반영 순서 (1)과 같은 방법(`scripts/hermes/README.md` 152줄의 `sqlite3 … ".backup …"`)으로 `hejo.db` 사본을 만들어 SSD에도 한 벌 둔다. 그날의 자동 사본(`data-날짜.bin`)은 하루 한 벌뿐이라 이것을 대신하지 않는다.
3. 고용 원본을 한 번 더 비운다(`hermes -p hejo-hire memory reset --yes`, `memory off`, 담당 전용 도구 넷이 꺼졌는지 봄). 실패하면 승인받아 그 프로필만 지운다.
4. **새 판** 저장소에서 `bash scripts/hermes/install.sh 97b0c4f8` → `bash scripts/hermes/service.sh restart`. 되돌린 동안에도 `scripts/hermes`의 명령은 새 판 저장소의 것만 쓴다. `rollback.sh`는 제거 도구이므로 쓰지 않는다.

맥 앱(저절로 내려가지 않는다): 맥마다 자동 업데이트를 끄고 GitHub Release v0.8.18의 ZIP으로 손으로 바꾼다. 서버까지 되돌렸으면 v0.8.18 폴더에서 `publish-app.sh --zip <그 ZIP> --force`로 게시도 되돌린 뒤 자동 업데이트를 다시 켠다.

되돌린 뒤 남는 상태:

| 남는 것 | 옛 판에서 | 할 일 |
|---|---|---|
| 답하는 중·줄 선 글 | 시작할 때 모두 '중단'으로 닫고 다시 실행하지 않는다. 헤드가 맡긴 일이면 헤드에게 실패로 보고돼 다시 맡길 수 있다 | 위 1번. 남았으면 후속 답이 오는지 본 뒤 오지 않은 것만 다시 보낸다 |
| 정해진 글로 남긴 알림(`note_`) | 글은 그대로 보이고 다시 실행되지 않는다. 옛 헤드는 그 내용을 모른다 | 답할 때 무슨 일인지 함께 적는다 |
| 세 번 실패하고 기다리던 부탁 | 한 번 더 실패하면 '실패'로 끝난다 | 조용한 시간을 피하면 거의 남지 않는다 |
| 다시 넣은 정리 작업, 5분 쉬기 | 그대로 이어서 하고 시각이 지나면 풀린다 | 없음 |
| 헤드 안내 번호 | 옛 안내가 한 번 다시 붙는다. 헤드 저장소의 파일을 붙이는 기능이 없어진다 | 없음 |
| SSD의 `data-*.bin`·`data.json`·`icloud` | 무시한다. HEJO 자료의 새 백업과 7일 정리가 알림 없이 멈춘다 | 다시 올릴 생각이면 그대로 둔다. 아니면 승인받아 가장 새것 하나만 남긴다 |
| 맥의 iCloud 백업 설정 | 옛 앱이 읽지 못해 외부 대화의 iCloud 백업도 멈춘다 | 옛 앱에서 '자동 백업 끄기'를 누르고 같은 암호로 다시 켠다. 그때까지 iCloud에 올린 파일은 손으로 정리한다 |
| 기기 허용 | 대부분 꺼진 것으로 보인다. 예전 허용이 되살아날 수 있다 | 기기 허용 화면을 한 번 본다 |
| 로그인 쿠키 | 그대로 쓴다. 약 30일 뒤 다시 로그인한다 | 없음 |
| 전용 프로필 `hejo-hire` | 이름만 보고 원본으로 쓰고 비우지 않는다 | 위 3번. 되돌린 동안 고용하지 않는다 |

돌아오지 않는 것: 이미 지운 옛 백업, 전용 프로필의 기억, 두 번 거절돼 지운 아이폰 알림 등록(아이폰에서 다시 켜면 된다), 반영할 때 지운 옛 전용 프로필. 그래서 B-01·B-04·H-03의 시험이 통과하기 전에는 반영하지 않는다.

## 7. 저장소 밖
갈래에 넣지 않고 이 대화가 직접 한다. 고치기 전에 원본을 저장소 밖에 복사해 둔다.

| 번호 | 원인 | 고침 |
|---|---|---|
| X1 설정 자동 보관. 끝까지 성공한 마지막 날은 12-04다 | (1) 12-05~12-12: 한 직원의 플러그인 폴더가 바로가기에서 진짜 폴더로 바뀌었는데 옛 경로로 커밋하려다 멈췄다 [확인]. (2) 12-14부터: Hermes 본체가 버전 태그 상태인데 브랜치 이름을 꼭 요구한다 [확인]. (3) 본체 보관이 실패하면 직원 설정까지 하나도 보관하지 않고 이유도 남기지 않는다 [확인]. (4) 기록이 원격과 갈라졌다(이쪽만 21개, 원격만 23개) [확인] | (1) 모양이 바뀐 옛 경로를 커밋 목록에서 뺀다. (2) 정확히 버전 태그 위면 태그 이름과 버전만 적는다. 태그도 아니면 지금처럼 멈춘다. (3) 본체가 실패해도 설정 보관은 이어 가고 끝에서 실패를 알린다. 오류 글을 300자까지 남긴다. (4) 새 worktree에서 병합 커밋으로 합친다. 되쓰기와 강제 올리기는 하지 않는다. 충돌은 문서 하나뿐이고 두 글을 모두 남긴다 |
| X2 별표 명령(8일에 1,243회) | zsh는 맞는 파일이 없는 별표가 있으면 명령을 실행하지 않는다 [확인] | `~/.zshrc`에 `setopt NO_NOMATCH` 한 줄 |
| X3 주간 정리(5회, 마지막 12-27) | 기록 옮기기만 시스템 파이썬이 직접 해서 외장 디스크에 쓰지 못하는 것으로 보인다 [추정] | 다른 단계처럼 Homebrew 파이썬으로 넘긴다. 실패해도 뒤의 정리는 이어 가고 완료 알림에 적는다 |

X1에서 지킬 것:
- 합친 결과를 보여 드리고 승인받기 전에는 로컬 main에 넣지 않는다. 매일 04:30 작업이 로컬 main을 묻지 않고 올리기 때문이다.
- 옛 개조 묶음이 들어 있는 로컬 커밋과 본체의 옛 개조 브랜치는 합치기와 올리기가 끝날 때까지 지우지 않는다. 다른 작업의 변경과 임시 보관은 건드리지 않는다.
- 고친 뒤 첫 실행은 올리지 않고 낮에 한다. 성공하면 11-29부터 멈춰 있던 공개판 자동 게시도 다시 돌기 시작하므로, 게시 없이 만든 결과를 먼저 보고 켠다. 12-03과 12-04에는 공개하면 안 되는 내용이 있어 거절된 기록이 있다.
- 병합하기 직전에 원격을 새로 받아 개수와 충돌을 다시 센다.

X4 직원 도구는 `staff-tools.md`에 따로 계획했다. 결정이 필요한 것이 있어 시작 전에 따로 여쭙는다.

## 8. 하지 않는 것
- 실패한 시험을 자동으로 다시 돌리는 장치. S를 고친 뒤 앱 전체 시험을 다시 재고 남은 실패만 본다(records-5).
- Hermes 전체 백업, 예비 모델, 파일 되돌리기. 직원의 Hermes 세션은 이 백업에 없으므로, 새 맥에 되살리면 직원이 옛 대화의 맥락을 기억하지 못할 수 있다.
- 외부 대화 사본을 서버에 되돌리기, 프로젝트 작업 폴더의 백업, 앱의 복원 단추.
- 아이폰 웹앱의 '다른 직원을 기다림' 표시(records-4, 1차 웹앱에서 일부러 뺀 기능. 사용자 확인). records-17의 나머지 셋은 실제 빈틈이 아니다.
- 사용자가 고를 것: 재시작할 때 가는 아이메시지 알림(gap-4), 비밀번호 원격 접속(gap-5), 문자 기능의 전체 디스크 접근 권한(db-5).

스크롤 재현 코드: `/tmp/hejo-scroll-probe-0818`(컴퓨터를 다시 켜면 사라질 수 있다. 저장소에 넣지 않는다).
