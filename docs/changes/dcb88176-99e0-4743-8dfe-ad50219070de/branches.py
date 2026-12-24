"""갈래와 담당 파일의 원본(v3). 실행하면 겹침을 검사하고 상태 블록용 JSON을 낸다.

  python3 -I branches.py                  상태 블록용 JSON
  python3 -I branches.py table            tasks.md의 갈래 표
  python3 -I branches.py keep             tasks.md의 유지 파일 표
  python3 -I branches.py check <저장소>   기존 웹앱 파일이 모두 갈래·공유·유지 중 정확히 하나인지
"""
import json, subprocess, sys
W='plugin/dashboard/webapp/'; T='plugin/tests/webapp/'; P='plugin/tests/'; S='scripts/webapp/'
B=[
('S1','상태·동기화·전송 대기줄','어려움',[W+'js/store.js',W+'js/session.js',W+'js/outbox.js',T+'store.test.mjs',T+'session.test.mjs',T+'outbox.test.mjs'],
 'design 3·4절의 session·outbox·store. 헤드 프로젝트로 시작, 첫 주제 자동 열기, 끝까지 읽기, 최근 10개 주제 메모리, 평가 우선 규칙, 읽음·전달 모으기, 알림에서 열기. AC 3·4·9·18·19'),
('HDR','위쪽 막대·이름 칸·개수','보통',[W+'js/views/header.js',W+'js/counts.js',W+'css/header.css',T+'counts.test.mjs'],
 'LightHeader·LightTopicSummary 옮김. counts.js는 topicSummary(state) → {topics, running, waiting, runningCount, waitingCount, elsewhere}. 다른 프로젝트 요청의 노란 점. AC 1·3·4'),
('PRJ','프로젝트 창','보통',[W+'js/views/projects.js',W+'css/projects.css'],
 '직원 이름, Hermes 연결·실시간 상태, 프로젝트 목록(✓, 헤드 기본, 확인 필요·진행 중), 알림 줄(notify 창 열기), 사용자 이름·로그아웃(미확인 재시도는 기존 login.js가 보인다), 끊김 때 다시 연결. AC 3·18'),
('TOP','주제 목록·진행 중·확인 필요','보통',[W+'js/views/topics.js',W+'css/topics.css'],
 '세 목록과 검색, 안 읽음, 더 읽기, 빈 목록의 새 주제. 다른 프로젝트의 확인 필요도 구분해 보인다. AC 1·3·4'),
('NEW','새 주제 카드','어려움',[W+'js/newtopic.js',W+'js/views/newtopic.js',W+'css/newtopic.css',T+'newtopic.test.mjs'],
 '맥 TopicStartCard 옮김. 응답 유실 뒤 잠그고 같은 요청으로만 재시도(1시간), 계약 오류 본문이 있는 4xx 거절 뒤에만 새 번호(401은 결과 모름), 헤드 변경 경고, 바깥 누르기 규칙. AC 7'),
('OFA','관제실 그림 묶음','어려움',[S+'build_office.py',W+'office/',P+'test_webapp_office.py'],
 'design 5절 형식(WebP near_lossless 60, 앞층은 무손실)으로 413+213컷과 낮밤 그림 생성. --check는 모든 컷·모든 칸의 최대 차이로 판정하고 --report <파일>에 동작별 컷 수·바이트·최댓값과 그 컷·칸을 JSON으로 남긴다. 끝나면 작업 문서 폴더의 evidence/office-build.json으로 저장한다. 원본 해시와 저작권 표시를 NOTICE.json에 둔다. AC 6'),
('OFM','관제실 동작 선택 논리','어려움',[W+'js/office/motion.js',S+'office_trace/',T+'office-motion.test.mjs',T+'fixtures/office-motion.json'],
 'OfficeMotion.swift 옮김. Swift 원본을 그대로 컴파일해 여러 시각·신호·손가락·난수의 기록을 만들고 전부 대조. AC 5'),
('OFD','관제실 낮밤','어려움',[W+'js/office/daylight.js',S+'daylight_trace/',T+'office-daylight.test.mjs',T+'fixtures/office-daylight.json'],
 'OfficeDaylight.swift의 계산과 그리기 옮김. 계산값은 Swift 기록과 대조. AC 5·6'),
('OFP','관제실 재생기와 칸','어려움',[W+'js/office/player.js',W+'js/views/office.js',W+'css/office.css',T+'office-player.test.mjs'],
 '바뀐 칸만 그리기, 나눠 받기, 가려짐·키보드·동작 줄이기, 손가락 따라보기, TWR 표시, 헤드 없음 안내. AC 1·5·17'),
('HED','대화 카드 머리와 주제 메뉴','보통',[W+'js/views/chathead.js',W+'js/copytext.js',W+'css/chathead.css',T+'copytext.test.mjs'],
 '편명·상태 타일, 방패 안내, 전체 대화 복사, … 메뉴, 제목 120자, 보관, 삭제 확인. AC 1·2·9'),
('LST','대화 목록과 스크롤','어려움',[W+'js/views/chat.js',W+'css/chat.css'],
 '따라 내려가기, 이전 글, 읽던 자리, 본 것으로 표시, 빈 화면·연결 카드. 스크롤 중 레이아웃 재계산 최소화. AC 1·9·17'),
('ROW','말풍선 한 줄','어려움',[W+'js/views/chatrow.js',W+'js/markdown.js',W+'css/chatrow.css',W+'css/markdown.css',T+'markdown.test.mjs',T+'chatrow.test.mjs'],
 '평가·복사·읽음·음성·고급 표시, 직원 사진, 활동·활주로, CLEARED 도장, 위임 줄(다른 프로젝트 주제 열기), 재시도, 결과물·첨부 칩. 바뀐 조각만 그리기. AC 1·2·9·17'),
('CMP','입력창','어려움',[W+'js/views/composer.js',W+'css/composer.css',T+'composer.test.mjs'],
 '맥 입력 카드, 정지·대기·끼워 넣기, 받는 직원, 대기 글 목록, 지난 글 불러오기 버튼, 조합 처리, 붙여넣기. 설정 칩은 views/settings.js의 mountSettingChips를 붙인다. AC 1·2·9·12'),
('ATT','파일 첨부와 사진 보기','어려움',[W+'js/attach.js',W+'js/views/attachments.js',W+'css/attachments.css',T+'attach.test.mjs'],
 '고르기·붙여넣기, 한도, 올리기·재시도, 첨부 칩 줄(mountStrip(root, deps, readKey)), 축소본과 사진 보기는 canvas. AC 7·8·18'),
('SET','모델·추론·권한·사용량','보통',[W+'js/settings.js',W+'js/views/settings.js',W+'css/settings.css',T+'settings.test.mjs'],
 '칩과 원(mountSettingChips(root, deps, read)), 선택 창 네 개, 다음 답부터 적용 안내, 압축, Bypass 확인 창. AC 2·10'),
('CMD','/commands·/skills·@ 목록','어려움',[W+'js/commands.js',W+'js/views/menu.js',W+'css/menu.css',T+'commands.test.mjs'],
 'spec의 명령 표 13개, 스킬 문장, 직원 고르기, 도움말. AC 2·11·12'),
('APR','허락·질문 카드','보통',[W+'js/views/approvals.js',W+'css/approvals.css'],
 '맥 모양과 문구로. 확인 필요에서 온 카드로 이동, 다른 주제에서 온 요청의 "그 대화 보기". 0.4초 누름 방지, 건너뛰기, 직접 입력, 결제 허락 거절만, 결과 모름 규칙 유지. AC 1·2·19'),
('SEC','보안 입력 카드','어려움',[W+'js/secure.js',W+'js/views/secure.js',W+'css/secure.css',T+'secure.test.mjs'],
 'design 7절의 값·숫자판·그림 숫자판·대기 카드. AC 13'),
('SCR','브라우저 조작 화면','어려움',[W+'js/securescreen.js',W+'js/views/securescreen.js',W+'css/securescreen.css',T+'securescreen.test.mjs'],
 '카드 하나에 하나인 제어 헤더(GET·POST·완료 모두, 닫았다 다시 열어도 같은 값), 화면 순차 읽기, 누름·스크롤·글자·키, 출처 확인, 연결 끊김. AC 13'),
('VEN','음성 엔진 이식','어려움',[S+'sync_voice.py',W+'js/voice/engine.js',W+'js/voice/controller.js',W+'js/voice/korean.js',W+'js/voice/hermes/',W+'js/voice/shim/',P+'test_webapp_voice_sync.py',T+'voice-engine.test.mjs'],
 'design 6절. 두 번째 통화, 마이크·소리 정리, 전역 되돌리기. AC 14·15'),
('VCL','통화 진행과 요금 관문','어려움',[W+'js/voice/call.js',W+'js/voice/desk.js',W+'js/voice/replytext.js',W+'js/voice/gate.js',T+'voice-call.test.mjs',T+'voice-desk.test.mjs'],
 'M/Voice/Call 옮김. 끝나는 이유, 늦은 응답, 음성 주제 찾기, 다른 주제를 보는 중에도 진행. AC 14·18'),
('VUI','통화 버튼과 통화 줄','보통',[W+'js/views/voice.js',W+'css/voice.css'],
 'VoiceCallButton·VoiceCallBar·VoiceCallText 옮김. 켜기 안내 창, 실패 문구, 다시 통화. AC 2·14'),
('PSV','아이폰 알림 서버','어려움',['plugin/hejo_app/push/','plugin/hejo_app/api.py','plugin/hejo_app/runtime.py','plugin/hejo_app/store.py','plugin/pyproject.toml','plugin/uv.lock','scripts/hermes/check-deps.sh',P+'test_push.py',P+'test_contract_examples.py'],
 'design 8절의 서버. RFC 8291 부록 예제 값으로 암호화 확인, 전송 함수를 바꿔 끼워 재시도·정리·보류·열쇠 교체 확인. 등록은 지금 gate를 실은 PUT으로만 생기고, 보내기 직전마다 등록이 남아 있고 그 종류가 켜져 있는지 본다. 등록이 0이면 이벤트를 구독하지 않는다. 문구와 규칙은 맥 Swift 원본을 읽어 대조. check-deps.sh에 httpx·cryptography 추가. test_contract_examples는 확장 경로 6 → 11만. AC 16·18'),
('PCL','아이폰 알림 앱 쪽','어려움',[W+'sw.js',W+'js/push.js',W+'js/views/notify.js',W+'css/notify.css',T+'push.test.mjs',T+'sw.test.mjs'],
 'design 8절의 웹앱. 알림 창(모든 기기 끄기 포함), 앱 안 배너, 아이콘 숫자, 보임 알리기, 누름 처리. 켠 직후 “모든 종류의 알림을 켰어요. 필요 없는 종류는 아래에서 끄세요”를 보인다. 등록은 켜기 버튼에서만 만들고 저절로 다시 등록하지 않는다(8절의 상태 표와 동작의 순서). AC 16·18'),
('TSV','대역 서버와 브라우저 도구','어려움',[P+'webapp_server.py',P+'webapp_cdp.py'],
 'contracts 3절의 이름과 모양 그대로 만든다. 기존 함수 이름은 유지. 도구 자체를 확인하는 짧은 시험은 webapp_cdp.py·webapp_server.py를 직접 실행해 보고한다. AC 전체의 기반'),
('BT1','기존 흐름 브라우저 시험','보통',[P+'test_webapp_browser.py'],
 '기존 시험의 뜻은 유지하고 새 화면에 맞춘다. 시험을 지우거나 느슨하게 하지 않는다. 아이콘 SVG 예외는 contracts 1절 그대로. AC 18(대화·초안)·19'),
('BT2','새 기능 브라우저 시험','어려움',[P+'test_webapp_light.py'],
 '치수, 버튼 전수(최저선)와 contracts 4절 핵심 버튼의 기대 요청, 프로젝트, 새 주제, 첨부, 설정, 명령, 보안 입력, 통화, 알림. 진행 중 "미확인"과 숫자, 로그아웃·사용자 변경 뒤 첨부·마이크·알림 등록이 남지 않는지. contracts 4절 끝의 거짓 통과 방지 항목 전부. AC 1·2·3·4·7~14·16·18'),
('PRF','부드러움 측정','어려움',[P+'test_webapp_smooth.py'],
 'spec 부드러움 기준 2번의 다섯 장면과 빈 페이지 기준값. 장면이 실제로 일어났는지 확인하고 일부러 멈추면 실패하는 자체 시험을 둔다(contracts 4절). AC 17'),
('CHK','실제 Hermes·사파리 엔진 확인','보통',['scripts/hermes/compat_webapp.py','scripts/hermes/test_webapp_compat.py',S+'webkit_check.swift',S+'check-webkit.sh'],
 'PUT·PATCH·DELETE와 다른 사이트 거절, 새 화면의 사파리 엔진 흐름(아이콘 SVG 예외는 contracts 1절 그대로), sw.js와 그림 파일의 형식. AC 19·20'),
]
SHARED=[W+'index.html',W+'manifest.json',W+'css/base.css',W+'css/sheet.css',W+'js/main.js',W+'js/contract.js',W+'js/api.js',W+'js/dom.js',W+'js/ui.js',W+'js/views/sheet.js',W+'js/views/artifact.js',W+'css/artifact.css',
 T+'api.test.mjs',T+'ui.test.mjs',T+'testids.json',P+'test_webapp_static.py','docs/api-contract.md','docs/ARCHITECTURE.md','plugin/README.md',S+'README.md','docs/changes/dcb88176-99e0-4743-8dfe-ad50219070de/']
KEEP=[
(W+'js/views/login.js','로그인·재로그인. 새 화면에서도 같은 자리와 이름을 쓴다'),(W+'css/login.css','위와 같음. 색은 base.css 변수를 쓴다'),
(W+'js/artifacts.js','결과물 읽기 규칙. 화면만 바뀐다'),(W+'js/events.js','이벤트 스트림'),(W+'js/xhr.js','이벤트 스트림의 사파리 대응'),
(W+'js/viewport.js','키보드 높이. 이미 data-keyboard를 준다'),(W+'js/sha256.js','결과물 검사'),(W+'icons/','홈 화면 아이콘'),
(T+'artifacts.test.mjs','위 모듈의 시험'),(T+'events.test.mjs','위 모듈의 시험'),(T+'viewport.test.mjs','위 모듈의 시험'),(T+'xhr.test.mjs','위 모듈의 시험'),
(P+'test_webapp_js.py','단위 시험 실행기. 새 시험 파일을 저절로 모은다')]
def cover(a,b): return a==b or (a.endswith('/') and b.startswith(a)) or (b.endswith('/') and a.startswith(b))
allp=[(i,f) for i,_,_,fs,_ in B for f in fs]+[('SHARED',f) for f in SHARED]+[('KEEP',f) for f,_ in KEEP]
bad=[(x,y) for n,x in enumerate(allp) for y in allp[n+1:] if cover(x[1],y[1])]
assert not bad, bad
assert len({b[0] for b in B})==len(B)<=60
if sys.argv[1:2]==['check']:
    names=subprocess.run(['git','-C',sys.argv[2],'ls-files'],capture_output=True,text=True,check=True).stdout.split('\n')
    old=[n for n in names if n.startswith((W,T,S)) or (n.startswith((P,'scripts/hermes/')) and 'webapp' in n)]
    lost=[n for n in old if sum(cover(f,n) for _,f in allp)!=1]
    print(f'기존 웹앱 파일 {len(old)}개, 주인이 정확히 하나가 아닌 것 {len(lost)}개',*lost,sep='\n'); sys.exit(bool(lost) or not old)
elif sys.argv[1:]==['keep']:
    print('| 파일 | 그대로 두는 이유 |\n| --- | --- |')
    for f,why in KEEP: print(f"| `{f.replace(W,'W/').replace(T,'T/')}` | {why} |")
elif sys.argv[1:]==['table']:
    print('| ID | 갈래 | 난이도 | 담당 파일 | 할 일과 완료 기준 |\n| --- | --- | --- | --- | --- |')
    for i,t,d,fs,n in B: print(f"| {i} | {t} | {d} | {'<br>'.join('`'+f.replace(W,'W/').replace(T,'T/')+'`' for f in fs)} | {n} |")
else:
    print(json.dumps({'branches':[{'id':i,'title':t,'files':[f.rstrip('/') for f in fs],'dependsOn':[],'difficulty':d} for i,t,d,fs,_ in B],'sharedFiles':[f.rstrip('/') for f in SHARED]},ensure_ascii=False,separators=(',',':')))
