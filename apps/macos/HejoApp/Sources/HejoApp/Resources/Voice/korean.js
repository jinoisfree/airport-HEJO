// 음성 통화의 한국어 판정과 말 다듬기. 모두 순수 함수다.
//
// 입력은 음성을 받아 적은 글이라 띄어쓰기와 문장 부호를 믿을 수 없다. "말 전체" 판정은 글자와
// 숫자만 남겨 붙인 글(squash)을 처음부터 끝까지 맞춘다. 예외는 물음표다: "됐어"(그만)와
// "됐어?"(진행 질문)를 가르는 유일한 단서라 있으면 쓴다.
import { stripRuntimeStatusLines } from './hermes/speech-text.js'

// ── 공통 ────────────────────────────────────────────────────────────────

/** 이보다 긴 말은 끊기·취소·진행 질문·맞장구가 아니다. 정규식이 볼 길이도 함께 묶는다. */
const WHOLE_MAX_CHARS = 40

const squash = text => String(text ?? '').normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '')
const asks = text => /[?？]["'”’)\s]*$/.test(String(text ?? ''))

/** 말머리와 부르는 말. 뜻을 바꾸지 않으므로 앞뒤에 붙어도 무시한다. */
const LEAD =
  '(?:음|어|아|저기|저|그|자|있잖아|헤이|헤드(?:야|님|씨)?|네|넵|응|예|그래|그럼|아니야?|근데|오케이|알겠어|알았어|좋아|' +
  '고마워|고맙습니다|감사합니다|수고했어|수고하셨습니다|잘했어)요?'
/** 말끝의 인사와 부르는 말. */
const TAIL =
  '(?:헤드(?:야|님|씨)?|고마워|고맙습니다|감사합니다|수고했어|수고해|수고하셨습니다|수고하세요|잘했어|안녕|안녕히계세요|' +
  '잘있어|(?:이따|나중에|다음에|내일|또)+(?:봐|보자|얘기하자|얘기해|전화할게|연락할게))요?'

const whole = core => new RegExp(`^(?:${LEAD})*(?:${core})(?:${TAIL})*$`)

/** 말 전체가 `pattern`인가. */
function matchesWhole(pattern, text) {
  const said = squash(text)
  return said.length > 0 && said.length <= WHOLE_MAX_CHARS && pattern.test(said)
}

// ── 끊기와 취소 ─────────────────────────────────────────────────────────
//
// 애매한 "그만"과 "됐어"는 취소로 본다. 잘못 취소하면 다시 시키면 되지만, 잘못 끊으면 통화를
// 처음부터 다시 걸어야 한다. "그만"은 헤드의 말이나 일을 멈추라는 뜻일 때가 많고, "됐어"는
// "그건 필요 없어"에 가깝다. 통화를 끝내려면 "끊어 줘"나 "통화 그만"처럼 통화를 말해야 한다.

const CALL = '이?(?:음성|헤드)?(?:전화|통화|대화|콜)(?:를|을|는|은|도)?'
const WHEN = '(?:이제|이만|그만하고|그만|됐어|여기까지하고|여기서|일단|오늘은|슬슬|그냥|지금|바로|빨리|얼른|당장|먼저|좀|나는|난|나|내가|우리)*'
const PLEASE = '(?:줘|줘요|주세요|주라|주십시오|줄래|줄래요|주실래요|줄수있어|줄수있어요|주시겠어요|주시죠)'

const HANG_UP =
  `(?:끊|끈)(?:어${PLEASE}?|어요|어라|어도돼요?|어도됩니다|어야겠다|어야겠어요?|어야돼요?|어야해요?|자|읍시다|을게요?|을께요?|` +
  '을래요?|을거야|을거예요|는다|습니다|겠습니다|으세요|으시죠|고싶어요?)'
const END_CALL =
  `(?:종료|마무리)(?:${PLEASE}|해${PLEASE}?|해요|하자|합시다|할게요?|할께요?|할래요?|합니다|하겠습니다|시켜${PLEASE}?|부탁해요?)?|` +
  `(?:끝|끝내${PLEASE}?|끝내자|끝냅시다|끝낼게요?|끝낼께요?|끝낼래요?|끝내요|끝내겠습니다|마치자|마칠게요?|마치겠습니다)|` +
  `그만(?:해${PLEASE}?|해요|하자|합시다|할게요?|할께요?|할래요?)?|꺼${PLEASE}?`
const FAREWELL =
  '안녕히계세요|안녕히계십시오|잘있어요?|바이바이|빠이빠이|오늘은(?:이만|여기까지)(?:하자|할게요?|할께요?|하겠습니다|합시다)?'

const STOP = whole(`${WHEN}(?:${CALL})?${WHEN}${HANG_UP}|${WHEN}${CALL}${WHEN}(?:${END_CALL})|${FAREWELL}`)
const ASKED_TO = /(?:줘|주|줄|주실|주시)[가-힣]*$/

// 이유를 앞세운 "회의 들어가야 해서 끊을게". 끊겠다는 말 바로 앞이 이유나 인사로 끝나야 하므로
// "담배 끊을게"처럼 목적어가 바로 앞에 오면 맞지 않는다.
const REASON_END =
  '(?:(?:해|돼|가|와|어|아|여|려|라|워|나|져|쳐|커|파|빠|뻐|퍼)서|니까|이라|회의라|때문에|거든요?|(?:은|는|인)데|' +
  '야(?:해|돼|한다|된다)요?|(?:왔|됐|했|갔|있|없|졌)(?:어요?|다|네요?|고)|(?:한|간|온|된)다|갈게요?|가볼게요?|' +
  '고마워요?|고맙습니다|감사합니다)'
const STOP_WITH_REASON = new RegExp(
  `${REASON_END}${WHEN}(?:${CALL})?${WHEN}(?:끊|끈)(?:을게요?|을께요?|겠습니다|자|어야겠다|어야겠어요?)(?:${TAIL})*$`
)
/** 이유 속에 다른 끊을 것("구독은 안 봐서")이나 새 부탁("알려줘. … 끊을게")이 있으면 통화 이야기로 보지 않는다. */
const OTHER_THING =
  /담배|구독|금연|금주|요금|비싸|비싼|몸에|건강|그건|그거|이건|이거|(?:(?<![수기예미])술|커피|약|인터넷|와이파이|회선|보험|게임|유튜브|넷플릭스|멤버십|서비스|학원|거래|연락|야식|간식)(?:은|는|을|를|도|이|가)|줘(?!야|서)|주세요|부탁/
/** 첫 낱말이 "모임은"처럼 화제면 그것을 끊겠다는 말일 수 있다. */
const TOPIC_FIRST = /^(?!(?:나|저|우리|오늘|지금|이제|일단|여기|통화|전화)(?:은|는)$)[가-힣]+(?:은|는)$/
const LEAD_ONLY = new RegExp(`^(?:${LEAD})*$`)

function stopsWithReason(text) {
  const said = squash(text)
  if (said.length > WHOLE_MAX_CHARS || /[?？]/.test(text) || !STOP_WITH_REASON.test(said) || OTHER_THING.test(said)) return false
  const first = String(text).normalize('NFC').split(/\s+/).map(squash).find(word => !LEAD_ONLY.test(word))
  return !TOPIC_FIRST.test(first ?? '')
}

/** 말 전체가 통화를 끊자는 뜻인가. 물음표가 붙으면 부탁("끊어 줄래?")만 받는다. */
export function isStop(text) {
  return (matchesWhole(STOP, text) && (!asks(text) || ASKED_TO.test(squash(text)))) || stopsWithReason(text)
}

const THIS_WORK =
  '(?:(?:방금|아까|지금|그|이|저|하던|하는|시킨|말한|부탁한)*(?:거|것|건|일|작업|요청|질문|부탁|답변|답|말|설명|얘기|검색|조사)' +
  '(?:는|은|을|를|도)?)?'
const CANCEL_WHEN = '(?:이제|일단|잠깐|잠시|지금|당장|빨리|그냥|바로|얼른|좀|더)*'
const CANCEL_VERB =
  `(?:취소|중단|중지)(?:해${PLEASE}?|해요|하자|할게요?|할래요?|하세요|시켜${PLEASE}?|${PLEASE}|부탁해요?)?|` +
  `그만(?:좀)?(?:해${PLEASE}?|해요|하자|합시다|할게요?|할래요?|하세요|해도돼요?|둬요?|두자|두세요)?|` +
  `그만(?:말|얘기|이야기|설명|답|검색|조사)해${PLEASE}?|그만(?:찾아|읽어)(?:봐|${PLEASE})?|` +
  `멈춰${PLEASE}?|멈춰봐|멈추자|멈추세요|스톱|스탑|관둬|` +
  `하지마(?:요|세요|라)?|하지말아${PLEASE}|안해도(?:돼요?|됩니다|될것같아요?)|` +
  `필요없어요?|필요없습니다|신경쓰지마(?:요|세요)?|잊어버려|잊어${PLEASE}|없던(?:일|걸|거)로(?:해${PLEASE}|하자)|` +
  '됐어요?|됐습니다'
const CANCEL = whole(`${CANCEL_WHEN}${THIS_WORK}${CANCEL_WHEN}(?:${CANCEL_VERB})(?:그만(?:해|둬)?|취소해)?`)

/** 말 전체가 하던 일을 멈추라는 뜻인가. 통화는 이어진다. `isStop`과 함께 참이 되지 않는다. */
export function isCancel(text) {
  return !isStop(text) && matchesWhole(CANCEL, text) && (!asks(text) || ASKED_TO.test(squash(text)))
}

// ── 진행 질문 ───────────────────────────────────────────────────────────

const SUBJECT =
  '(?:(?:방금|아까|지금|그|이|시킨|말한|부탁한|물어본)*(?:거|것|건|일|작업|요청|질문|답변|답|결과|조사|검색|확인|정리)(?:은|는|이|가|도)?)?'
const STILL = '(?:아직도?|이제|지금|벌써|혹시|그래서|대충|도대체|좀)*'
const ASK_END = '(?:나요?|니|냐|습니까|을까요?|는지요|지요|죠)'

/** 물음표가 없어도 진행을 묻는 말. "얼마나 걸려?"는 앞 화제를 묻는 말일 수 있어 뺐다. */
const STATUS = whole(
  `${STILL}${SUBJECT}${STILL}(?:` +
    [
      `(?:거의)?다(?:됐|되었|끝났|완료됐)(?:어요?|${ASK_END})`,
      `(?:거의)?다?(?:됐|되었|했|끝났|끝냈|마쳤|완료됐|찾았|나왔)${ASK_END}`,
      `멀었(?:어요?|${ASK_END})`,
      `어디까지(?:했|됐|갔|왔|찾았|진행됐|진행했|확인했|하고있|되고있|진행되고있)(?:어요?|${ASK_END})`,
      `얼마나(?:더)?(?:남았|됐|했|진행됐)(?:어요?|${ASK_END})`,
      '왜이(?:렇게|리)오래걸려요?',
      '(?:시간)?얼마나더(?:걸려요?|걸리나요?|걸릴까요?|걸릴것같아요?|기다려야(?:돼|해)요?|기다리면(?:돼|되)요?)',
      '언제(?:쯤)?다(?:돼요?|되나요?|될까요?|끝나요?|끝나나요?)|언제까지기다려야(?:돼|해)요?',
      `(?:진행|진척)(?:상황|상태|률)?(?:은|이|을)?(?:좀)?(?:어때요?|어떤가요|어떻게돼요?|어떻게되나요|알려${PLEASE}|말해${PLEASE})`,
      '상황(?:은|이)?(?:좀)?(?:어때요?|어떤가요)',
      `(?:어떻게|잘)(?:돼가|되가|되어가|돼가고있|되고있|진행되고있)(?:어요?|요|${ASK_END})?`,
      `어떻게됐(?:어요?|${ASK_END})`,
      `(?:뭐|뭘|무엇을)하(?:고있(?:어요?|${ASK_END})|는중(?:이야|이에요|인가요?|이니))`
    ].join('|') +
    ')'
)

/** 물음표가 있어야 진행 질문인 말. 없으면 "됐어"(그만)나 "다 했어"(내가 마쳤다)일 수 있다. */
const WORKING = '(?:하고있|찾고있|확인하고있|작업하고있|일하고있)(?:어요?|는거야|는거예요)|(?:하는|찾는|확인|작업|진행|처리)중(?:이야|이에요|인가요?|이니)?'
const STATUS_IF_ASKED = whole(
  `${STILL}${SUBJECT}${STILL}(?:(?:거의)?다?(?:됐|되었|했|끝났|끝냈|마쳤|완료됐|찾았|나왔)어요?|다|끝|완료|진행상황(?:은|이)?|안됐어요?|안끝났어요?|${WORKING})|` +
    '아직(?:도|이야|이에요|인가요?|이니)?'
)
/** "아직"이 붙으면 물음표 없이도 묻는 말로 본다. */
const STILL_GOING = whole(`아직도?${SUBJECT}(?:안됐어요?|안끝났어요?|${WORKING})`)

/** 말 전체가 진행을 묻는 말인가. */
export function isStatusQuestion(text) {
  return (
    matchesWhole(STATUS, text) || matchesWhole(STILL_GOING, text) || (asks(text) && matchesWhole(STATUS_IF_ASKED, text))
  )
}

// ── 부탁과 맞장구 ───────────────────────────────────────────────────────

const REACTION = new RegExp(
  '^(?:(?:음|어|아|오|와|우와|헐|흠|아하|오호|이야|응|네|넵|예|그래|그렇구나|그렇군|그렇네|그러네|그러게|그렇지|그렇죠|그런가|그렇습니까|' +
    '그러자|맞아|맞네|맞다|맞습니다|알겠어|알겠다|알았어|알겠습니다|이해했어|확인했어|오케이|오케|좋아|좋네|좋다|좋습니다|굿|고마워|고맙다|고맙습니다|' +
    '감사해|감사합니다|땡큐|수고했어|수고하셨습니다|잘했어|대단하네|대단하다|대박|진짜|정말|참|신기하네|신기하다|재밌네|재밌다|다행이다|다행이네|' +
    '괜찮아|괜찮네|미안|미안해|죄송합니다|아니|아니야|뭐야|어디보자|어머니|세상에|안녕|안녕하세요|헤드(?:야|님)?|하하|ㅋ|ㅎ)요?)+$'
)

const REQUEST_END = new RegExp(
  '(?:' +
    [
      PLEASE,
      '(?:줬으면|주면)(?:해|좋겠어|좋겠는데|돼|안돼|고맙겠어)요?',
      '부탁(?:해|해요|합니다|드려요|드립니다|할게|할게요)?',
      '(?:어|아|해|려|여|와|가|춰|꿔|켜|써|줘)(?:봐|봐요|보세요|봐라)',
      '(?:하|되|찾|보|보내|만들|열|닫|읽|쓰|적|넣|빼)(?:자|세요|십시오)',
      '해라',
      '(?<!니|으)까요?',
      '(?:있|없|하|되|됐|했|았|었|였|겠|오|맞|쓰|주|좋)(?:나요?|니|습니까)',
      '(?:은|인|한|운|던|는|른)가요?',
      '(?<!왜)냐|(?:입|합|됩)니까',
      '(?:뭐|뭔|뭘|무엇|얼마|누구|언제|어디|며칠|몇시|몇분|몇도|몇개|몇명|몇번)(?:야|지|예요|이에요|에요|이야|이지|니|죠|요|인데|인지)?',
      '어때요?|어떡해요?|어떻게(?:해|돼|하지|되지)요?|왜요?|왜(?:그래|이래)요?',
      '(?:알고|듣고|보고|하고)싶어요?|궁금해요?',
      '(?:오늘|내일|모레|이번주|다음주|주말|지금)?(?:날씨|일정|뉴스|할일|환율|기온|메일)'
    ].join('|') +
    ')$'
)

/** 묻는 낱말이 가운데 있는 말("뭐 먹을 거야", "왜 안 돼"). */
const QUESTION_WORD =
  /뭐(?:가|를|로|부터|먹|하|할|해|있|라고|였|냐|임)|뭘|무엇|무슨|어디(?:서|에|로|야|가|까지|있|로)|언제|누가|누구|어떻게|얼마|어느|어떤|몇|왜(?!냐)/

/** "불 꺼", "다시 해"처럼 '줘' 없이 시키는 말. 짧은 낱말은 마지막 어절이 통째로 같을 때만 본다. */
const COMMAND_WORD = /^(?:꺼|켜|써|빼|해|봐|열어|닫아|읽어|적어|넣어|틀어|찾아|골라|지워|보내|알려|보여|말해|고쳐|바꿔|만들어|잡아|옮겨|올려|내려|멈춰)$/
const COMMAND_END =
  /(?:알려|찾아|보내|읽어|열어|닫아|적어|넣어|바꿔|고쳐|만들어|지워|골라|틀어|옮겨|(?:계산|정리|요약|번역|확인|검색|추천|설명|예약|등록|추가|저장|비교|시작|계속|작성|전송|복사|삭제|수정|준비|조사|분석|검토|처리|정정|변경|전환)해)$/
const COMMAND_ALONE = /^(?:계속|다시|다음(?:거|것|꺼)?|처음부터|자세히|짧게|크게|천천히)$/
/** 묻는 낱말이 있어도 묻지 않는 말("왜 그런지 알 것 같네", "어떻게든 해 볼게"). */
const NOT_QUESTION = /(?:니까|어서|아서|는데|네|구나|겠다|할게|할께|볼게|갈게|줄게)요?$|^어디보자/

function looksAsked(sentence) {
  const said = squash(sentence)
  if (!said || REACTION.test(said.slice(0, WHOLE_MAX_CHARS * 2))) return false
  if (asks(sentence)) return true
  if (REQUEST_END.test(said) || COMMAND_END.test(said) || COMMAND_ALONE.test(said)) return true
  if (COMMAND_WORD.test(squash(String(sentence).trim().split(/\s+/).at(-1)))) return said.length > 1
  return QUESTION_WORD.test(said) && !NOT_QUESTION.test(said)
}

const sentencesOf = text => String(text ?? '').normalize('NFC').split(/(?<=[.!?？。])\s+|\n+/)

/** 짧아도 일을 시키거나 묻는 말인가. 끊기·취소·진행 질문은 새 부탁이 아니다. */
export function isRequest(text) {
  if (isStop(text) || isCancel(text) || isStatusQuestion(text)) return false
  return sentencesOf(text).some(looksAsked)
}

// ── 고급 모델 요청 ──────────────────────────────────────────────────────

/** 앞에 있어도 부탁의 내용이 아닌 말. 이것만 남으면 요청이 없다고 본다. */
const BARE = new RegExp(
  `^(?:${LEAD}|이제|지금|이번(?:에는|엔|만|은)?|이건|이거|이것|이것만|그건|그거|요건|요거|하나만|한번만?|한번|일단|혹시|그냥|좀|그리고|그러면|` +
    '(?:이|그|이번)?(?:질문|문제)(?:은|는|만|도)?|(?:답변|답|대답)(?:은|는|을|를)?|너|네가|에이아이|ai)*$'
)
const isBare = text => {
  const said = squash(text)
  return said.length <= WHOLE_MAX_CHARS && BARE.test(said)
}

/** 물건을 고르거나 사는 말. "고급 모델로 추천해 줘"는 제품 이야기다. */
const SHOPPING = '(?:추천|골라|고르|찾아|구매|구입|주문|예약|빌려|렌트|견적|비교|보여|나온|나오|출시|섭외|교체|사 ?(?:줘|줄|고|려|야|자))'
const SHOPPING_NEXT = new RegExp(`^(?:(?:하나|좀|몇 ?개|더|한번) ?)*${SHOPPING}`)
const SHOPPING_ANY = new RegExp(SHOPPING)
const CHANGE_NEXT = /^(?:(?:다시|좀) ?)*(?:바꿔|바꾸|전환|교체|업그레이드|변경)/

/** 모델을 바꿔 답하지 말라거나, 이미 한 일·가정을 말하는 이어짐. */
const NOT_ASKED_NEXT =
  /^(?:(?:다시|답|대답|답변|생각) ?)*(?:했|한 ?(?:거|것|답|다)|하면|하는 ?(?:거|게|것)|할 ?(?:까|때|지|필요)|해 ?(?:줬|줘서|주는 ?(?:거|게)|주면|준|봤|볼|도|야)|하고 ?있|하지?(?:마|말|않)|안 ?(?:해|하|써|쓰)|못 ?(?:해|하|써|쓰)|말고|돼|되|(?:써|사용해|이용해) ?(?:줬|줘서|도|야))/

const POLITE = '(?:줘|주세요|줄래|주라|주실래|주시겠어|줄 ?수 ?있어|봐 ?줘|봐 ?주세요|봐)'
/** "해 줘"처럼 내용 없이 맡기는 말. 부탁의 내용이 앞에 없으면 함께 뺀다. "다시"는 내용이라 남는다. */
const GENERIC = new RegExp(
  '^(?:(?:좀|한 ?번|빨리|얼른|바로|꼭) ?)*(?:(?:답변?|대답|말|처리|생각)(?:을|를)? ?)?(?:좀 ?)?' +
    `(?:해 ?${POLITE}|부탁(?:해|드려|합니다|드립니다)?|하자|할래|할게|(?:바꿔|전환해|돌려|써|사용해|이용해|켜|불러) ?${POLITE}|(?:해|바꿔|써|켜)(?=$|[.,!]))` +
    '요?(?!서|야|도|는|던|고|한)'
)
const CONNECT = /^(?:바꿔서|바꾸고|전환해서|써서|사용해서|이용해서|켜서|켜고|돌려서|해서|하고|해 ?주고) ?/

const MODEL = '(?:(?:ai|인공지능|에이아이) ?)?(?:모델|모드|추론)(?! ?하우스)'
const TO_USE = '(?:으?로|(?:을|를)?(?: ?좀)? ?(?=(?:써|사용해|이용해|켜|불러) ?))'
const INSTEAD = '(?:(?:이|지금|가벼운|빠른|작은) ?모델 ?말고 ?)?'

const STRONG_MODEL = new RegExp(`${INSTEAD}(?:최고급|고급|고성능|최상위|상위|딥|심층|원래) ?${MODEL}${TO_USE}`, 'gi')
const WEAK_MODEL = new RegExp(
  `${INSTEAD}(?:(?:더|제일|가장|좀 ?더) ?)?(?:좋은|똑똑한|강력한|강한|센|큰|비싼|깊은|높은|뛰어난) ?${MODEL}${TO_USE}`,
  'gi'
)
const MODEL_TO_HIGH = /모델(?:을|은)? ?(?:좀 ?)?(?:더 ?)?(?:최고급|고급|상위|(?:좋은|똑똑한|높은) ?(?:걸|것|거))(?:으로|로)/g
const HIGH_ONLY = /고급(?: ?(?:답변?|대답))?으로/g
const THINK_DEEP = new RegExp(
  '(?:(?:좀|조금|더|아주|정말|한번) ?){0,3}(?:깊게|깊이(?: ?있게)?|신중하게|신중히|곰곰이|곰곰히|충분히|오래) ?(?:더 ?)?(?:생각|고민|추론)(?:을)? ?(?:좀 ?)?' +
    `(?:(해서|하고(?: ?나서)?|한 ?(?:다음|뒤|후)에?|해 ?보고)|해 ?${POLITE}요?|해(?=$|[.,!]))(?!서|야|도|는|던|았|고|려|니| ?있| ?싶)`,
  'g'
)
const FIRST_PERSON = /(?:내가|나는|나도|제가|저는|저도|우리가)$/

const asksSomething = text => sentencesOf(text).some(looksAsked)

/** 한 번에 한 말로는 나올 수 없는 길이. 이보다 길면 살피지 않는다. */
const DEEP_MAX_CHARS = 3_000

/** 고급 요청 표현의 자리 `[시작, 끝]`. 없으면 null. `text`는 `tidy`를 거친 글이다. */
function findDeep(text) {
  if (text.length > DEEP_MAX_CHARS) return null
  const search = (pattern, accept) => {
    for (const match of text.matchAll(pattern)) {
      const start = match.index
      const end = start + match[0].length
      const before = text.slice(0, start)
      const clause = before.split(/[.!?？。] /).at(-1)
      const after = text.slice(end).replace(/^[\s,]*(?:좀 )?/, '')
      if (accept({ after, before, clause, match })) return [start, end]
    }
    return null
  }
  const over = after => /^[\s.,!]*$/.test(after)
  const wanted = after => !NOT_ASKED_NEXT.test(after) && (over(after) || GENERIC.test(after) || asksSomething(after))
  // "냉장고를 고급 모델로 바꿔 줘"는 냉장고 이야기다.
  const changesOther = (clause, after) => CHANGE_NEXT.test(after) && !isBare(clause)

  return (
    search(
      STRONG_MODEL,
      ({ after, clause }) => wanted(after) && !SHOPPING_NEXT.test(after) && !changesOther(clause, after)
    ) ??
    // "좋은 모델로"는 제품에도 흔히 쓰므로 답을 맡기는 말이 바로 이어질 때만 받는다.
    search(
      WEAK_MODEL,
      ({ after, clause }) =>
        wanted(after) &&
        !changesOther(clause, after) &&
        (over(after)
          ? isBare(clause) || (asksSomething(clause) && !SHOPPING_ANY.test(clause))
          : GENERIC.test(after) || /^(?:다시 ?|한번 ?)*(?:답|대답|생각|고민|설명|정리|요약|분석|검토|바꿔서|써서|해서)/.test(after))
    ) ??
    search(MODEL_TO_HIGH, ({ after, clause }) => isBare(clause.replace(/헤드 ?$/, '')) && (over(after) || GENERIC.test(after))) ??
    search(HIGH_ONLY, ({ after, clause, before }) =>
      isBare(clause)
        ? wanted(after) && !SHOPPING_ANY.test(after)
        : over(after) && asksSomething(before) && !SHOPPING_ANY.test(before)
    ) ??
    search(
      THINK_DEEP,
      ({ after, clause, match }) => !FIRST_PERSON.test(squash(clause).slice(-10)) && (!match[1] || asksSomething(after))
    )
  )
}

const tidy = text => String(text ?? '').normalize('NFC').replace(/\s+/g, ' ').trim()

/** 답을 만드는 모델을 고급으로 해 달라는 말이 들어 있는가. */
export function wantsDeep(text) {
  return findDeep(tidy(text)) !== null
}

/** 고급 요청 표현을 뺀 나머지 요청. 남는 것이 없으면 빈 문자열이다. */
export function stripDeepRequest(text) {
  let rest = tidy(text)
  let removed = false
  // 한 말에 두 번까지는 흔하다("고급 모델로 깊게 생각해서 답해 줘").
  for (let turn = 0; turn < 4; turn += 1) {
    const found = findDeep(rest)
    if (!found) break
    removed = true
    const before = rest.slice(0, found[0]).trimEnd()
    const cut = Math.max(before.lastIndexOf('. '), before.lastIndexOf('! '), before.lastIndexOf('? ')) + 1
    let clause = before.slice(cut)
    let after = rest.slice(found[1]).replace(/^[\s,]*(?:좀 )?/, '').replace(CONNECT, '')
    const generic = GENERIC.exec(after)
    if (generic && (isBare(clause) || looksAsked(clause))) {
      after = after.slice(generic[0].length)
      if (isBare(clause)) clause = ''
    }
    rest = `${before.slice(0, cut)} ${clause.replace(/,\s*$/, '')} ${after}`
      .replace(/\s+/g, ' ')
      .replace(/ ([.,!?])/g, '$1')
      .replace(/([.!?])[.,!]+/g, '$1')
      .replace(/^[\s.,!?]+/, '')
      .replace(/[\s,]+$/, '')
  }
  return removed && isBare(rest) ? '' : rest
}

// ── 음성 모델의 빈 약속 ─────────────────────────────────────────────────

const PROMISE_MAX_CHARS = 60
const PROMISE_ACK =
  /^(?:(?:네|넵|예|응|그래요?|알겠습니다|알겠어요?|좋아요|좋습니다|물론이죠|물론입니다|그럼요|오케이|음|아|자|좋은 질문이(?:에요|네요))[\s,]+)+/
const PROMISE_HOLD =
  /^(?:(?:잠시|잠깐|조금)만(?:요| ?기다려 ?(?:주세요|주십시오|줘요?|주시겠어요|주시면))?|기다려 ?주세요)(?=$|[\s,])[\s,]*/
const PROMISE_HOLD_LAST = /[\s,](?:잠시|잠깐|조금)만(?:요| ?기다려 ?주세요)$/
const PROMISE_WORK =
  /확인|체크|찾|알아|살펴|조회|검색|계산|조사|정리|비교|분석|검토|가져|불러|보내|저장|추가|등록|예약|작성|만들|처리|진행|요청|전달|물어|(?:바로|금방|곧) ?(?:알려|해|할)|준비/
const PROMISE_END =
  /(?:(?:볼|할|드릴|올|둘|낼|줄|찾을|만들)(?:게|께)요?|겠습니다|겠어요|고 있어요|고 있습니다|는 중이에요|는 중입니다|중이에요|중입니다)$/
/** "원하시면 찾아볼게요"는 제안이고, "3시인데 더 확인해 볼게요"는 답이 들어 있다. */
const PROMISE_OFFER = /(?<![화라장측전방표])면(?=[\s,])/
const PROMISE_ANSWERED = /(?<!모르겠|모르)(?:인데|는데|은데|한데|지만|이고|이며|니까)(?=[\s,])/

/** 음성 모델이 확인해 보겠다고만 하고 답은 하지 않은 짧은 말인가. */
export function promisesWork(text) {
  // "기다려 주시겠어요?"는 되묻는 말이 아니다.
  const line = tidy(text).replace(/기다려 ?주시겠어요\?/, '기다려 주세요.')
  if (!line || line.length > PROMISE_MAX_CHARS || /[?？]|:(?!\d)\s*\S/.test(line)) return false
  let promised = false
  for (const part of line.split(/[.!…~。]+/)) {
    let said = `${part.trim()} `.replace(PROMISE_ACK, '').trim()
    if (!said) continue
    const held = said.replace(PROMISE_HOLD, '').replace(PROMISE_HOLD_LAST, '')
    if (held !== said) promised = true
    said = held.trim()
    if (!said) continue
    if (!PROMISE_WORK.test(said) || !PROMISE_END.test(said) || PROMISE_OFFER.test(said) || PROMISE_ANSWERED.test(said)) {
      return false
    }
    promised = true
  }
  return promised
}

// ── 앱이 시키는 말 ──────────────────────────────────────────────────────

/** 0~23시의 인사 한 문장. */
export function greeting(hour) {
  if (hour >= 5 && hour < 11) return '좋은 아침이에요, 무엇을 도와드릴까요?'
  if (hour >= 11 && hour < 18) return '안녕하세요, 무엇을 도와드릴까요?'
  if (hour >= 18 && hour < 22) return '좋은 저녁이에요, 무엇을 도와드릴까요?'
  if (hour >= 22 || (hour >= 0 && hour < 5)) return '늦은 시간이네요, 무엇을 도와드릴까요?'
  return '안녕하세요, 무엇을 도와드릴까요?'
}

/** 진행 안내 한 문장. 끝냈거나 찾았다고 말하지 않는다. 모르는 종류는 기다린다고만 한다. */
export function progressLine(kind, deep) {
  switch (kind) {
    case 'tool':
      return deep ? '고급 모델이 도구를 써서 알아보고 있어요.' : '도구를 써서 알아보고 있어요.'
    case 'skill':
      return deep ? '고급 모델이 익혀 둔 방법으로 처리하고 있어요.' : '익혀 둔 방법으로 처리하고 있어요.'
    case 'thinking':
      return deep ? '고급 모델이 깊게 생각하고 있어요.' : '답을 생각하고 있어요.'
    default:
      return deep ? '고급 모델의 답을 기다리고 있어요.' : '아직 답을 기다리고 있어요.'
  }
}

/** 허락·질문·보안 입력이 열렸을 때의 안내. 말로는 받지 않는다. */
export function attentionLine() {
  return '이건 말로 처리할 수 없으니 화면에서 확인해 주세요.'
}

// ── 소리 내 읽을 글 ─────────────────────────────────────────────────────
//
// 줄 단위로 앞에서부터 정한다. 다음 줄을 봐야 정해지는 것(표 머리, 문단 끝)은 그 줄이 올 때까지
// 마침표를 붙이지 않는다. 그래서 글이 이어져도 끝난 문장은 바뀌지 않고, 마지막 문장만 바뀔 수 있다.

/** 표는 이만큼만 읽고 나머지는 화면에 있다고 알린다. */
const TABLE_ROWS_SPOKEN = 6

const EMOJI =
  /(?:(?![©®™])\p{Extended_Pictographic}|[\u{1F1E6}-\u{1F1FF}\u{1F3FB}-\u{1F3FF}\u{FE0F}\u{200D}\u{20E3}\u{E0020}-\u{E007F}])+/gu
const YES_MARK = /^(?:✅|✔|☑|⭕)\uFE0F?$/u
const NO_MARK = /^(?:❌|✖|❎)\uFE0F?/u

// 주소 글자는 ASCII뿐이라 붙어 쓴 조사("https://…를")는 남는다.
const ADDRESS = String.raw`https?:\/\/[!#-&*-;=?-Z\\_a-z~]*[#-&*+\-/-9=@-Z\\_a-z~]`
const ADDRESS_IN_PARENS = new RegExp(String.raw`\( ?${ADDRESS} ?(?:\)|$)`, 'gi')
const ADDRESS_BARE = new RegExp(ADDRESS, 'gi')
const LINK_TARGET = String.raw`\]\((?:[^()\n]|\([^()\n]*\))*(?:\)|$)`
const IMAGE = new RegExp(String.raw`!\[([^\[\]\n]*)${LINK_TARGET}`, 'g')
const LINK = new RegExp(String.raw`\[([^\[\]\n]*)${LINK_TARGET}`, 'g')
const FILE_NAME = /^[\w.-]+\.\w{2,5}$/

/** 코드 조각과 그 밖의 글에 함께 쓰는 다듬기: 주소, 긴 경로, 긴 식별 번호, 밑줄. */
function speakTokens(text) {
  return text
    .replace(ADDRESS_IN_PARENS, '')
    .replace(ADDRESS_BARE, '링크')
    .replace(/https?:\/{0,2}$/i, '')
    .replace(/(?<![\w:/.~])(?:~|\.{1,2})?(?:\/[\w.@+-]+){2,}\/?/g, path => path.replace(/\/$/, '').split('/').at(-1))
    .replace(/(?<![\w-])[0-9a-f][0-9a-f-]{15,}(?![\w-])/gi, id => (/\d/.test(id) && /[a-f]/i.test(id) ? '식별 번호' : id))
    .replace(/(?<=[A-Za-z0-9])_+(?=[A-Za-z0-9])/g, ' ')
    .replace(/_+/g, '')
}

/** 한 줄 안의 표시를 걷어 낸다. */
function inline(line) {
  const codes = []
  return line
    .replace(/[\uE000\uE001]/g, '')
    .replace(/(`+)([^`]*)(?:`+|$)/g, (_, _ticks, code) => `\uE000${codes.push(speakTokens(code).trim()) - 1}\uE001`)
    .replace(/[ \t]*MEDIA:\S+/g, '')
    .replace(IMAGE, (_, alt) => (!alt.trim() || FILE_NAME.test(alt.trim()) ? '' : `이미지 ${alt}`))
    .replace(/!\[[^\]\n]*$/, '')
    .replace(LINK, (_, label) => (/^\^?\d{0,3}$/.test(label) ? '' : label))
    .replace(/\[\^?\d{1,3}\]|\[\^?\d*$/g, '')
    .replace(/<(https?:\/\/[^<>\s]*)>/gi, '$1')
    .replace(/<br ?\/?>/gi, ', ')
    .replace(/<\/?[a-z][^<>\n]*>|<!--[^<>\n]*-->|<\/?[a-z!][^<>\s]*$/gi, '')
    .replace(/&(nbsp|amp|lt|gt|quot);/g, (_, name) => ({ amp: '&', gt: '>', lt: '<', nbsp: ' ', quot: '"' })[name])
    .replace(/\\(?=[!-/:-@[-`{-~])/g, '')
    .replace(/[[\]]/g, '')
    .replace(/(?<![\p{L}\p{N}_])_{1,2}([^_\n]+)_{1,2}(?![A-Za-z0-9_])/gu, '$1')
    .replace(/~~(?=\S)[^~\n]+(?<=\S)~~/g, '')
    .replace(/~~+/g, '')
    .replace(/(\d) ?\*(?!\*) ?(?=\d)/g, '$1 곱하기 ')
    .replace(/\*+(?=\S)|(?<=\S)\*+|\*+$/g, '')
    .replace(/ ?(?:→|⇒|➡\uFE0F?|➔) ?/g, ', ')
    .replace(EMOJI, ' ')
    .replace(/[^\uE000\uE001]+/g, speakTokens)
    .replace(/\uE000(\d+)\uE001/g, (_, at) => codes[at])
    .replace(/[ \t]+/g, ' ')
    .replace(/\( ?\)/g, '')
    .replace(/ ([.,!?])/g, '$1')
    .replace(/([.!?…]),(?= )/g, '$1')
    .trim()
}

/** 코드 조각 밖의 `|`로 칸을 나눈다. */
function cellsOf(line) {
  let row = line.trim()
  if (row.startsWith('|')) row = row.slice(1)
  if (row.endsWith('|') && !row.endsWith('\\|')) row = row.slice(0, -1)
  const cells = ['']
  let code = false
  for (let at = 0; at < row.length; at += 1) {
    if (row[at] === '`') code = !code
    if (row[at] === '\\' && row[at + 1] === '|') {
      cells[cells.length - 1] += '|'
      at += 1
    } else if (row[at] === '|' && !code) cells.push('')
    else cells[cells.length - 1] += row[at]
  }
  return cells.map(cell => cell.trim())
}

function speakCell(cell) {
  if (YES_MARK.test(cell)) return '됨'
  if (NO_MARK.test(cell) && !cell.replace(NO_MARK, '').trim()) return '안 됨'
  if (/^[-–—]$/.test(cell)) return '없음'
  return inline(cell)
}

/** 표의 한 줄: 첫 칸은 이름처럼 그냥, 나머지는 "머리 값"으로 읽는다. */
function speakRow(headers, cells) {
  return cells
    .map((cell, at) => {
      const value = speakCell(cell)
      const name = headers[at] ?? ''
      return !value || !name || (at === 0 && !/^\d+$/.test(value)) ? value : `${name === '#' ? '번호' : name} ${value}`
    })
    .filter(Boolean)
    .join(', ')
}

const isTableRule = line => /^[\s|:-]+$/.test(line) && line.includes('-') && cellsOf(line).every(cell => /^:?-+:?$/.test(cell))

/** 끝에 붙은 `marks` 글자를 떼어 낸다(정규식은 같은 글자가 길게 이어지면 느리다). */
function dropEnd(text, marks) {
  let end = text.length
  while (end > 0 && marks.includes(text[end - 1])) end -= 1
  return text.slice(0, end)
}

/** 아직 어떤 줄이 될지 모르는 조각(제목·목록·구분선·코드 울타리의 첫 글자들). */
const UNDECIDED = /^(?:#{1,6}|[-+*=_•·]+|`{1,2}|~+|\||[-+*] \[[ xX]?\]?|\[[^\]]*\]:.*)$/
const RULE = /^(?:-{2,}|={2,}|\*{3,}|_{3,}|(?:- ){2,}-|(?:\* ){2,}\*)$/
const ITEM = /^(?:[-*+] +|[•·‣◦▪●○■□] *)/
/** "12. 25. 금요일" 같은 날짜는 번호 목록이 아니다. */
const NUMBERED = /^(\d{1,2})[.)] +(?!\d{1,2}\.)/

/**
 * 답 마크다운을 소리 내 읽을 한 줄 글로 바꾼다. 스트리밍 중의 누적 글을 그대로 넣어도 된다.
 * 코드는 읽지 않고 화면에 있다고 한 번만 알린다.
 */
export function speakable(markdown) {
  const text = stripRuntimeStatusLines(String(markdown ?? '').replace(/[\uD800-\uDBFF]$/, '').normalize('NFC')).replace(/\r\n?/g, '\n')
  const lines = text.split('\n')
  const last = lines.length - 1
  const notices = new Set()
  let spoken = ''
  let fence = null
  let table = null

  const add = (piece, joint = ' ') => {
    if (piece) spoken = spoken ? `${spoken}${joint}${piece}` : piece
  }
  /** 앞 덩이를 문장으로 끝맺는다. */
  const close = () => {
    if (spoken && !/[.!?…。！？]["'”’)」』]*$/.test(spoken)) spoken = `${dropEnd(spoken, ' ,;:')}.`
  }
  const notice = words => {
    close()
    if (!notices.has(words)) add(words)
    notices.add(words)
  }

  for (let at = 0; at <= last; at += 1) {
    const open = at === last // 줄바꿈이 아직 오지 않은 줄
    let line = lines[at].replace(/^\s*(?:> ?)+/, '').trim()

    if (fence) {
      if (line.startsWith(fence) && /^(`+|~+)$/.test(line)) fence = null
      continue
    }

    const opening = /^(`{3,}|~{3,})([^`]*)$/.exec(line)
    if (opening) {
      if (open) break
      fence = opening[1]
      notice(/^\s*(?:text|txt|plain|plaintext|markdown|md)?\s*$/i.test(opening[2]) ? '따로 묶은 내용은 화면에 있어요.' : '코드는 화면에 있어요.')
      continue
    }

    if (!line) {
      // 마지막 빈 줄은 줄바꿈 하나만 온 상태일 수 있다.
      if (!open) {
        close()
        table = null
      }
      continue
    }

    if (table) {
      if (line.includes('|')) {
        close()
        table.rows += 1
        if (table.rows <= TABLE_ROWS_SPOKEN) add(speakRow(table.headers, cellsOf(line)))
        else notice('표의 나머지는 화면에 있어요.')
        if (!open) close()
        continue
      }
      close()
      table = null
    }

    if (open && UNDECIDED.test(line)) break
    if (RULE.test(line)) {
      close()
      continue
    }
    if (/^\[[^\]]+\]: *\S+/.test(line)) continue

    if (line.includes('|')) {
      const next = lines[at + 1]
      const headers = cellsOf(line)
      const nextLine = next?.replace(/^\s*(?:> ?)+/, '') ?? ''
      if (at + 1 < last && isTableRule(nextLine) && cellsOf(nextLine).length === headers.length) {
        close()
        table = { headers: headers.map(speakCell), rows: 0 }
        at += 1
        continue
      }
      // 다음 줄이 표의 구분선이 될 수 있으면 기다린다.
      if (line.startsWith('|') && (open || (at + 1 === last && /^[\s|:-]*$/.test(nextLine)))) {
        close()
        break
      }
      if (line.startsWith('|')) {
        close()
        add(headers.map(speakCell).filter(Boolean).join(', '))
        close()
        continue
      }
      line = cellsOf(line).join(', ')
    }

    line = line.replace(/^(\d)\uFE0F?\u20E3\s*/u, '$1. ')
    const heading = /^#{1,6}\s+|^#{2,6}(?=\S)/.exec(line)
    const item = ITEM.exec(line)
    let lead = ''
    if (heading) line = line.slice(heading[0].length).replace(/\s+#+$/, '')
    else if (item) line = line.slice(item[0].length)
    // "**1. 첫째**", "**1.** 첫째", "### 1. 첫째"도 번호로 읽는다.
    line = line.replace(/^\*\*(\d{1,2}[.)])(?:\*\*)?(?= )/, '$1')
    const numbered = NUMBERED.exec(line)
    if (numbered) {
      line = line.slice(numbered[0].length)
      lead = `${numbered[1]}번, `
    } else if (open) line = line.replace(/^(\d{1,2})[.)]$/, '$1')

    const box = item && /^\[([ xX])\]\s+/.exec(line)
    if (box) {
      line = line.slice(box[0].length)
      lead += box[1] === ' ' ? '남은 일, ' : '끝난 일, '
    }
    if (NO_MARK.test(line)) lead += '안 됨, '

    const words = inline(line)
    const block = heading || item || numbered
    if (block) close()
    if (words) {
      // 문단 안의 줄바꿈은 짧게 쉰다. 문장이 끝났으면 그대로 잇는다.
      const pause = !block && spoken && !/[.!?…。！？,;:]["'”’)」』]*$/.test(spoken)
      add(lead + words, pause ? ', ' : ' ')
    }
    if (block && !open) close()
  }

  return dropEnd(spoken.replace(/\s+/g, ' ').trim(), ' ,;:(')
}
