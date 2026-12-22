// 음성 통화의 한국어 판정: 맞는 말과 틀린 말, 띄어쓰기를 없앤 꼴, 문장 부호가 붙은 꼴을 함께 본다.
import assert from 'node:assert/strict'
import test from 'node:test'

const base = new URL('../../../apps/macos/HejoApp/Sources/HejoApp/Resources/Voice/', import.meta.url)
const load = path => import(new URL(path, base))
const korean = await load('korean.js')
const {
  attentionLine,
  greeting,
  isCancel,
  isRequest,
  isStatusQuestion,
  isStop,
  progressLine,
  promisesWork,
  speakable,
  stripDeepRequest,
  wantsDeep
} = korean

/** 틀린 것을 모두 모아 한 번에 보인다. */
function check(judge, expected, texts) {
  const wrong = texts.filter(text => judge(text) !== expected)
  assert.deepEqual(wrong, [], `${judge.name}가 ${expected}여야 하는 말`)
}

/** 받아 적기가 흔들린 꼴. 물음표로 끝난 말은 물음표를 지킨다. */
function variants(text) {
  const asked = text.endsWith('?')
  const bare = text.replace(/[?.!]$/, '')
  const marks = asked ? ['?', ' ?'] : ['', '.', '!']
  return marks.flatMap(mark => [bare + mark, bare.replace(/ /g, '') + mark, `음, ${bare}${mark}`, `헤드야 ${bare}${mark}`])
}
const spread = texts => texts.flatMap(variants)

const STOPS = [
  '끊어 줘', '끊어줘', '이제 끊을게', '통화 종료해 줘', '그만 끊자', '끊어', '끊자', '끊을게요', '전화 끊어 주세요', '전화 끊을게',
  '이제 그만 끊자', '나 이제 끊는다', '통화 종료', '통화 끝내자', '통화 끝낼게요', '통화 그만하자', '대화 종료해 주세요', '이만 끊겠습니다',
  '고마워 이제 끊을게', '끊을게 고마워', '수고했어 끊자', '그만하고 끊어 줘', '안녕히 계세요', '오늘은 여기까지 할게', '전화 좀 끊어 줘',
  '끊어도 돼', '이제 끊어야겠다', '끊어 줄래?', '통화 종료해 줄래?', '끊을게 내일 봐',
  '아 됐어 끊어', '이 통화 끊어 줘', '여기까지 하고 끊자'
]
const NOT_STOPS = [
  '그 회의 끊어 줘', '담배 끊는 법 알려줘', '전화 끊고 나서 메일 보내줘', '담배 끊을게', '끊지 마', '아직 끊지 마', '전화 끊겼어?', '끊어?',
  '끊을까?', '끊어도 돼?', '회의 종료해 줘', '앱 종료해 줘', '종료해 줘', '통화 종료 버튼 어디 있어', '통화 내용 정리해 줘', '전화 끊어졌어',
  '엄마한테 전화해 줘', '통화 끝나면 알려줘', '통화 끝나고 메일 보내줘', '안녕', '그만', '됐어', '서버 끊어 줘', '구독 끊어 줘', '인터넷 끊어 줘',
  '끊어 읽어 줘', '여기서 끊어서 읽어 줘', '오늘은 여기까지 읽었어', '이제 끝내자', '전화', '통화', '헤드야', '', '   ', '?'
]
const STOPS_WITH_REASON = [
  '회의 들어가야 해서 끊을게', '이제 나가야 되니까 끊을게요', '알겠어 고마워 끊을게', '나 밥 먹으러 가야 해 이만 끊자', '회의 있어서 이만 끊겠습니다',
  '손님 왔어 끊을게', '배터리가 없어서 전화 끊어야겠다', '약속 있어서 끊을게', '지금 운전 중이라 끊을게요', '알려줘서 고마워 끊을게', '졸려서 이제 통화 끊을게',
  '수술 받으러 가야 돼서 끊을게', '나는 이제 자야 하니까 끊자', '회의 시작한다 끊을게 이따 봐', '메일 보내 줘야 해서 끊을게'
]
const NOT_STOPS_WITH_REASON = [
  '구독은 내가 끊을게', '담배 끊을게', '인터넷 끊을게요', '담배는 몸에 안 좋으니까 끊을게', '구독은 요즘 안 봐서 끊을게', '요금이 비싸서 끊을게',
  '술은 이제 힘들어서 끊어야겠다', '모임은 재미없어서 끊을게', '그건 필요 없어서 끊을게', '회의 들어가야 해서 담배 끊을게', '회의 들어가야 해서 끊을게?',
  '회의 들어가야 해서 끊을까?', '회의 들어가야 해서 끊어 줘', '회의 시작하면 끊을게', '이것만 듣고 끊을게', '이따 끊을게', '아직 할 말 있어서 안 끊을게',
  '약국에서 끊을게', '보고서 끊을게', '회의 있어서 끊을게라고 메일 보내줘'
]
const CANCELS = [
  '그만', '됐어', '그만해', '그만해 줘', '멈춰', '멈춰 줘', '취소', '취소해 줘', '취소해 주세요', '그거 취소해 줘', '방금 거 취소해', '하던 거 멈춰',
  '하던 일 중단해 줘', '작업 취소해 줘', '이제 됐어', '아니 됐어', '아니야 됐어', '그건 안 해도 돼', '안 해도 될 것 같아', '필요 없어', '하지 마', '그거 하지 마세요',
  '없던 걸로 해 줘', '그만둬', '이제 그만하자', '설명 그만해', '그만 말해', '됐어 고마워', '스톱', '취소해 줄래?', '됐어 그만해'
]
const NOT_CANCELS = [
  '일정 취소해 줘', '회의 취소해 줘', '예약 취소하는 법 알려줘', '내일 약속 취소됐어', '됐어?', '다 됐어', '다 됐어?', '음악 멈춰 줘', '서버 중단해 줘',
  '그만둘까 고민이야', '걱정하지 마', '취소 수수료 얼마야', '날씨 알려줘', '끊어 줘', '그만 끊자', '통화 그만', '잠깐만', '응', '고마워', ''
]
const STATUS = [
  '다 됐어?', '아직 멀었어?', '어디까지 했어?', '다 됐어', '아직 멀었어', '어디까지 됐어', '다 끝났어?', '거의 다 됐어?', '됐어?', '됐나요', '끝났어?',
  '아직이야?', '아직 안 됐어?', '아직도 하고 있어?', '얼마나 남았어?', '얼마나 더 걸려?', '얼마나 더 기다려야 돼?', '진행 상황 알려줘', '진행 상황 어때?',
  '어떻게 돼 가?', '어떻게 됐어?', '그거 어떻게 됐어?', '잘 되고 있어?', '지금 뭐 하고 있어?', '찾았어?', '아까 부탁한 거 다 됐어?', '작업 다 끝났어?',
  '하는 중이야?', '언제 다 돼?', '아까 시킨 일 어디까지 했어?', '결과 나왔어?', '다 됐습니까', '아직이야 헤드야?', '진행 상황은?', '왜 이렇게 오래 걸려'
]
const NOT_STATUS = [
  '회의 준비 다 됐는지 확인해줘', '됐어', '이제 됐어', '회의 준비 다 됐어?', '밥 다 됐어?', '프로젝트 진행 상황 알려줘', '어디까지 가는 버스야?',
  '회의 끝났어?', '얼마나 걸려?', '다 했어', '찾았어', '확인했어', '몇 시야?', '날씨 어때?', '다 됐으면 메일 보내줘', '서울까지 얼마나 걸려?', '아직', '응', ''
]

test('끊기는 말 전체가 끊자는 뜻일 때만 참이다', () => {
  check(isStop, true, spread(STOPS))
  check(isStop, false, spread(NOT_STOPS))
})

test('이유를 앞세워 끊겠다고 해도 끊고, 다른 것을 끊겠다는 말은 아니다', () => {
  check(isStop, true, spread(STOPS_WITH_REASON))
  // 띄어쓰기를 없애면 "모임은" 같은 화제를 가릴 수 없어, 그 한 문장은 띄어 쓴 꼴만 본다.
  check(isStop, false, spread(NOT_STOPS_WITH_REASON).filter(text => !text.includes('모임은재미없어서')))
  check(isStop, false, ['내일 일정 알려줘. 회의 있어서 끊을게', '내일 비 와? 나가야 해서 끊을게'])
})

test('취소는 하던 일만 멈추고, 애매한 "그만"과 "됐어"를 맡는다', () => {
  check(isCancel, true, spread(CANCELS))
  check(isCancel, false, spread(NOT_CANCELS))
})

test('진행 질문은 말 전체가 진행을 물을 때만 참이다', () => {
  check(isStatusQuestion, true, spread(STATUS))
  check(isStatusQuestion, false, spread(NOT_STATUS))
})

test('끊기·취소·진행 질문은 서로 겹치지 않고 새 부탁도 아니다', () => {
  const all = spread([...STOPS, ...NOT_STOPS, ...STOPS_WITH_REASON, ...NOT_STOPS_WITH_REASON,...CANCELS, ...NOT_CANCELS, ...STATUS, ...NOT_STATUS])
  for (const text of all) {
    const hits = [isStop, isCancel, isStatusQuestion, isRequest].filter(judge => judge(text)).map(judge => judge.name)
    assert.ok(hits.length <= 1, `${text}: ${hits}`)
  }
})

test('짧은 부탁과 질문은 참, 맞장구와 감탄은 거짓이다', () => {
  check(isRequest, true, [
    ...spread([
      '날씨 알려줘', '오늘 일정 뭐야', '메일 보내줘', '불 꺼 줘', '몇 시야', '왜?', '지금 몇 시야?', '내일 비 와?', '일정 추가해 줘', '이거 번역해 줘',
      '점심 추천해 주세요', '회의 취소해 줘', '계속해', '다시 해 줘', '읽어 줘', '요약해', '메일 확인해 봐', '환율 얼마야', '주말에 뭐 하지', '오늘 날씨',
      '시작하자', '내일 일정 부탁해', '누가 보냈어', '어디 있어', '뭐라고?', '그 회의 끊어 줘', '회의 언제야', '날씨 어때요', '도와줘', '궁금해'
    ]),
    '불 꺼', '응 그렇게 해 줘', '아 그렇구나. 그럼 내일은 어때?', '좋아, 메일 보내줘'
  ])
  check(
    isRequest,
    false,
    spread([
      '응', '아 그렇구나', '고마워', '네', '좋아', '알겠어', '알겠습니다', '아하', '와 대박', '진짜?', '정말?', '응?', '그래 고마워', '맞아', '아니야', '괜찮아',
      '오 좋네', '수고했어', '그렇구나 고마워', '잘했어', '뭐야', '바쁘니까', '재밌네요', '신기하다', '내가 할게', '비가 오네', '회의 끝났어', 'ㅋㅋㅋ', ''
    ])
  )
})

test('고급 모델을 원하는 말만 참이다', () => {
  check(wantsDeep, true, [
    '고급 모델로 해줘', '고급모델로해줘', '고급 모델로 해 줘.', '음, 고급 모델로 해줘', '헤드야 고급 모델로 해 주세요!', '더 좋은 모델로 다시 답해줘',
    '더좋은모델로다시답해줘', '이건 깊게 생각해서 답해줘', '이건 깊게 생각해서 답해 줘.', '고급 모델로 이번 주 일정 정리해줘', '이번 주 일정 정리해줘. 고급 모델로.',
    '이번 주 일정 요약 고급 모델로 해줘', '고급 모델 써 줘', '고급 모델을 써서 답해줘', '고급 모델 사용해 주세요', '고급으로 해줘', '고급 답변으로 부탁해',
    '모델을 고급으로 바꿔줘', '고급 모델로 바꿔서 이번 주 일정 정리해줘', '고급 모드로 답해줘', '좀 더 깊이 생각해 줘', '신중하게 생각하고 답해 주세요',
    '더 똑똑한 모델로 설명해줘', '원래 모델로 답해줘', '가벼운 모델 말고 고급 모델로 해줘', '이직하는 게 좋을까? 깊게 생각해 봐', '고급 모델로 할 일 정리해줘',
    '고급 모델로 한국 역사 알려줘', '고급 모델로 해 줄래?', '고급 AI 모델로 답해줘', '일정 정리해 줘 고급으로'
  ])
  check(wantsDeep, false, [
    '고급 식당 찾아줘', '고급 과정 추천해줘', '모델 하우스 알아봐줘', '고급 식당찾아줘', '고급식당찾아줘.', '모델하우스 알아봐줘!', '고급 모델하우스로 안내해줘',
    '냉장고 고급 모델로 추천해 줘', '냉장고를 고급 모델로 바꿔 줘', '고급 모델로 추천해줘', '고급 모델 차 알아봐 줘', '더 좋은 모델로 노트북 추천해줘',
    '더 좋은 모델 나왔어?', '고급 모델이 뭐야?', '고급 모델로 하지 마', '고급 모델 쓰지 마', '고급 모델로 해줘서 고마워', '고급 모델로 하면 얼마나 걸려?',
    '고급 모델 말고 빠른 모델로 해줘', '고급 모델 사용법 알려줘', '내가 깊게 생각해 봤는데 그건 아니야', '깊게 생각하는 법 알려줘', '깊이 생각하지 마',
    '깊게 생각해 볼게', '호텔은 고급으로 예약해줘', '객실은 고급으로 해줘', '모델 알려줘', '패션 모델 사진 찾아줘', '영어 고급 회화 자료 찾아줘', '고급 휘발유 넣어야 해?',
    '날씨 알려줘', '깊게 생각해 줘서 고마워', '자동차 모델을 더 좋은 걸로 바꿔줘', '깊게 생각하고 있어?', '고급 모델로 답해 준 거야?', ''
  ])
})

test('고급 요청만 빼고 나머지를 남긴다', () => {
  for (const [said, rest] of [
    ['고급 모델로 해줘', ''],
    ['고급모델로해줘', ''],
    ['음, 헤드야 고급 모델로 해 주세요.', ''],
    ['이건 깊게 생각해서 답해줘', ''],
    ['고급 모델을 써서 답해줘', ''],
    ['고급 모델로 깊게 생각해서 답해줘', ''],
    ['고급으로 해줘', ''],
    ['모델을 고급으로 바꿔줘', ''],
    ['더 좋은 모델로 다시 답해줘', '다시 답해줘'],
    ['고급 모델로 이번 주 일정 정리해줘', '이번 주 일정 정리해줘'],
    ['헤드야 고급 모델로 이번 주 일정 정리해줘.', '헤드야 이번 주 일정 정리해줘.'],
    ['이번 주 일정 정리해줘. 고급 모델로 해줘.', '이번 주 일정 정리해줘.'],
    ['이번 주 일정 정리해줘, 고급 모델로.', '이번 주 일정 정리해줘.'],
    ['고급 모델로 해줘. 이번 주 일정 정리해줘.', '이번 주 일정 정리해줘.'],
    ['고급 모델로 해줘 이번 주 일정 정리해줘', '이번 주 일정 정리해줘'],
    ['이번 주 일정 요약 고급 모델로 해줘', '이번 주 일정 요약 해줘'],
    ['고급 모델로 바꿔서 회의록 요약해줘', '회의록 요약해줘'],
    ['이건 깊게 생각해서 답해줘. 이직하는 게 좋을까?', '이직하는 게 좋을까?'],
    ['이직하는 게 좋을까? 깊게 생각해 봐', '이직하는 게 좋을까?'],
    ['고급 식당 찾아줘', '고급 식당 찾아줘'],
    ['', '']
  ]) assert.equal(stripDeepRequest(said), rest, said)
})

test('확인해 보겠다고만 한 말을 알아본다', () => {
  check(promisesWork, true, [
    '네, 확인해 볼게요', '잠시만요', '네, 확인해 볼게요.', '네 확인해볼게요', '알겠습니다. 바로 찾아보겠습니다.', '잠깐만요, 찾아볼게요.', '일정을 확인해 드릴게요.',
    '잠시만 기다려 주세요.', '네, 잠시만요. 날씨를 확인하고 있어요.', '지금 찾아보는 중이에요.', '메일 보내 드릴게요.', '바로 알려 드릴게요.', '화면을 확인해 볼게요.',
    '잘 모르겠는데 확인해 볼게요.', '금방 알아볼게요 잠시만요', '네! 잠시만 기다려 주시겠어요?', '조금만 기다려 주시면 확인해 드릴게요.'
  ])
  check(promisesWork, false, [
    '내일은 비가 와요.', '3시에 회의가 있어요. 더 확인해 볼게요.', '회의는 3시인데, 더 확인해 볼게요.', '어느 도시를 확인할까요?', '확인해 볼까요?', '원하시면 찾아볼게요.',
    '잠시만요, 어느 도시 말씀이세요?', '잠시만요, 어느 도시 말씀이세요', '확인했어요.', '확인해 보니: 3시예요.', '화면에서 확인해 주세요.', '네.', '천천히 말할게요.',
    '무엇을 도와드릴까요?', attentionLine(), ''
  ])
})

test('인사와 안내는 짧은 존댓말 한 문장이다', () => {
  const lines = [attentionLine(), ...Array.from({ length: 24 }, (_, hour) => greeting(hour)), greeting(undefined)]
  for (const kind of ['tool', 'skill', 'thinking', null, undefined, 'other']) {
    for (const deep of [true, false]) {
      const line = progressLine(kind, deep)
      lines.push(line)
      assert.match(line, /있어요\.$/)
      assert.doesNotMatch(line, /했|됐|찾았|끝/)
      assert.equal(line.includes('고급'), deep)
    }
  }
  for (const line of lines) {
    assert.match(line, /요[.?]$/)
    assert.ok(line.length <= 40 && !/[.?!]./.test(line), line)
  }
  assert.match(greeting(8), /아침/)
  assert.match(greeting(20), /저녁/)
  assert.match(greeting(2), /늦은/)
  assert.match(attentionLine(), /화면에서 확인해 주세요/)
})

test('마크다운 표시를 읽지 않고 뜻을 남긴다', () => {
  for (const [markdown, spoken] of [
    ['내일은 **맑고** _따뜻해요_.', '내일은 맑고 따뜻해요.'],
    ['## 오늘 일정\n\n- 10시 회의\n- **2시** 보고\n', '오늘 일정. 10시 회의. 2시 보고.'],
    ['순서는 다음과 같아요:\n1. 파일 열기\n2. 저장하기', '순서는 다음과 같아요. 1번, 파일 열기. 2번, 저장하기'],
    ['자세한 건 [회의록](https://example.com/a_(b)?c=1)을 보세요.', '자세한 건 회의록을 보세요.'],
    ['https://example.com/a/b.html를 보세요.', '링크를 보세요.'],
    ['공지(https://example.com)가 나왔어요.', '공지가 나왔어요.'],
    ['![회의실 사진](https://example.com/a.png)\n\n보이시죠?', '이미지 회의실 사진. 보이시죠?'],
    ['좋아요 😊! 갈까요 👨‍👩‍👧?', '좋아요! 갈까요?'],
    ['`git status`를 실행하세요.', 'git status를 실행하세요.'],
    ['고쳤어요.\n\n```js\nconst a = 1\n```\n\n확인해 보세요.', '고쳤어요. 코드는 화면에 있어요. 확인해 보세요.'],
    ['초안이에요.\n```\n안녕하세요\n```\n', '초안이에요. 따로 묶은 내용은 화면에 있어요.'],
    ['| 요일 | 날씨 | 기온 |\n| --- | :-: | --: |\n| 월 | 맑음 | 3도 |\n| 화 | 비 | - |\n\n끝이에요.', '월, 날씨 맑음, 기온 3도. 화, 날씨 비, 기온 없음. 끝이에요.'],
    ['항목 | 상태\n---|---\n로그인 | ✅\n결제 | ❌\n', '로그인, 상태 됨. 결제, 상태 안 됨.'],
    ['- [x] 메일\n- [ ] 전화\n', '끝난 일, 메일. 남은 일, 전화.'],
    ['> 인용이에요.\n\n---\n\n다음이에요.', '인용이에요. 다음이에요.'],
    ['3 * 4는 12예요. 기온은 -5도, 3~5시예요.', '3 곱하기 4는 12예요. 기온은 -5도, 3~5시예요.'],
    ['회의는 ~~3시~~ 4시예요[1].', '회의는 4시예요.'],
    ['read_file로 `/srv/data/report.pdf`를 읽었어요.', 'read file로 report.pdf를 읽었어요.'],
    ['날짜는\n12. 25. 금요일이에요.', '날짜는, 12. 25. 금요일이에요.'],
    ['가격은 1,000원이고 비율은 3.5예요.<br>끝', '가격은 1,000원이고 비율은 3.5예요. 끝'],
    ['답은\n42', '답은, 42'],
    ['**1. 첫째**\n내용이에요.', '1번, 첫째. 내용이에요.'],
    ['', '']
  ]) assert.equal(speakable(markdown), spoken, markdown)
  const rows = Array.from({ length: 9 }, (_, at) => `| 도시${at} | ${at}도 |\n`).join('')
  const long = speakable(`| 도시 | 기온 |\n|---|---|\n${rows}`)
  assert.match(long, /도시5, 기온 5도\. 표의 나머지는 화면에 있어요\.$/)
})

const STREAMED = `## 오늘 일정

오늘은 **회의가 두 개** 있어요. 자세한 건 [회의록](https://example.com/notes?id=1)을 보세요!
첫 회의는 10시예요

1. **주간 회의** — 3층
2. 보고 준비 😊

| 시간 | 장소 |
| --- | --- |
| 10시 | 3층 |
| 2시 | **본사** |

코드는 이래요:

\`\`\`python
print("안녕. 하세요.")  # | 표 | 아님 |
\`\`\`

- \`read_file\`로 읽었어요
- 기온은 -5도예요

---

이름 | 상태
--- | ---
로그인 | ✅

![지도](https://example.com/map.png)

> 끝이에요. 더 필요한 게 있으세요?`

/** 뒤에 다른 문장이 이어져 이미 읽었을 수 있는 부분: 마지막 문장을 뺀 앞부분. */
const settled = spoken => spoken.split(/(?<=[.!?…]["'”’)\]]*)\s+/).slice(0, -1).join(' ')

test('스트리밍: 글자마다 끊어도 끝난 문장은 바뀌지 않는다', () => {
  const full = speakable(STREAMED)
  for (let at = 0; at <= STREAMED.length; at += 1) {
    const early = settled(speakable(STREAMED.slice(0, at)))
    assert.ok(full.startsWith(early), `${at}자: ${early}`)
  }
  assert.doesNotMatch(full, /[*#`|_]|https?:|print|안녕\./)
})

test('스트리밍: 닫히지 않은 코드와 아직 모르는 표 머리는 내지 않는다', () => {
  assert.equal(speakable('고쳤어요.\n\n``'), '고쳤어요.')
  assert.equal(speakable('고쳤어요.\n\n```js\nconst a = 1\nlet b'), '고쳤어요. 코드는 화면에 있어요.')
  assert.equal(speakable('비교예요.\n\n| 이름 | 가'), '비교예요.')
  assert.equal(speakable('비교예요.\n\n| 이름 | 값 |\n| --'), '비교예요.')
  assert.equal(speakable('비교예요.\n\n| 이름 | 값 |\n| --- | --- |\n| 사과 | 3'), '비교예요. 사과, 값 3')
  assert.equal(speakable('[회의록](https://exam'), '회의록')
})

test('스트리밍: 지켜지지 않는 경우(알려진 한계)', () => {
  // 마지막 문장은 뒤가 이어지며 바뀔 수 있다.
  assert.equal(speakable('주소는 http'), '주소는 http')
  assert.equal(speakable('주소는 https://example.com'), '주소는 링크')
  // 취소선이 닫히기 전에 그 안에서 문장이 끝나면 이미 낸 문장이 사라진다.
  assert.equal(speakable('~~3시예요. 아니'), '3시예요. 아니')
  assert.equal(speakable('~~3시예요. 아니요.~~ 4시예요.'), '4시예요.')
})

test('옮겨 온 통화 코드에 끼워도 같은 판정이 나온다', async () => {
  const { useLanguage } = await load('shim/language.js')
  const words = await load('hermes/voice-stop-word.js')
  const promise = await load('hermes/voice-live-promise.js')
  useLanguage({ isCancel, isRequest, isStatusQuestion, isStop, promisesWork })
  assert.ok(words.isVoiceStopCommand('이제 끊을게') && !words.isVoiceStopCommand('그 회의 끊어 줘'))
  assert.ok(!words.isVoiceStopCommand('그만') && words.isVoiceTaskCancel('그만'))
  assert.ok(words.isVoiceRequestWords('날씨 알려줘') && !words.isVoiceRequestWords('고마워'))
  assert.equal(words.withoutStatusQuestions('로마로 바꿔 줘. 다 됐어?'), '로마로 바꿔 줘.')
  assert.ok(promise.promisesWork('네, 확인해 볼게요') && !promise.promisesWork('확인해 볼까요?'))
  useLanguage({})
})

test('문자열이 아닌 값에도 던지지 않는다', () => {
  for (const value of [undefined, null, 3]) {
    for (const judge of [isStop, isCancel, isStatusQuestion, isRequest, wantsDeep, promisesWork]) assert.equal(judge(value), false)
    assert.equal(typeof stripDeepRequest(value), 'string')
    assert.equal(typeof speakable(value), 'string')
  }
})

test('긴 입력에서 급격히 느려지지 않는다', () => {
  const pieces = [
    '음', '아하', '하', '그만 ', '이제 ', '지금 ', '더 ', '고급 ', '고급 모델로 ', '깊게 생각 ', '좀 더 ', '다시 ', '네, ', '잠시만요 ', '확인 ', '끊어 줘 ', '해서 ', '가야 해서 끊을게 ', ' ', '\n', '\n\n',
    '*', '**', '_', '_a', '`', '``` ', '[', ']', '](', '![', '[a](', '[a](b(', '(', '<', '<a', '|', '| a ', '|-', '~~', '~~a', '~~~\n', '#', '- ', '1. ', '> ', '/a', '/a ', '~/', 'a.',
    'https://', 'https://a.', '0a', 'a-', '\\', '&amp;', '😊', '→', '3*', 'MEDIA:', '\uE000', '.', '? ', '| a | b |\n', '|-|-|\n', '```\n'
  ]
  const judges = [isStop, isCancel, isStatusQuestion, isRequest, wantsDeep, stripDeepRequest, promisesWork, speakable]
  const slow = []
  for (const piece of pieces) {
    for (const end of ['', 'x', '해줘', '끊을게']) {
      const text = piece.repeat(Math.ceil(20_000 / piece.length)) + end
      for (const judge of judges) {
        const started = performance.now()
        judge(text)
        const took = performance.now() - started
        if (took > 500) slow.push(`${judge.name} ${JSON.stringify(piece)} ${Math.round(took)}ms`)
      }
    }
  }
  assert.deepEqual(slow, [])
})
