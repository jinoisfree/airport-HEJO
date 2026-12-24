#!/usr/bin/env python3
"""스킬 장터 화면을 눈으로 확인할 때 쓰는 가짜 Hermes 웹앱(표준 라이브러리만). 실제 Hermes·모델·호스트와 관계가 없다.

  python3 -I scripts/ui-smoke/skill_market_server.py --port N [--skills DIR] [--catalog-rows N | --catalog-json FILE]

- 로그인: user@example.com / pw_example_1 (docs/api-examples의 가짜 값).
- --skills 는 `<분류>/<스킬>/SKILL.md` 모양의 폴더다. 주면 공식 목록을 거기서 읽고(열 때마다 다시 읽는다), 없으면 작은 예시 목록을 쓴다.
- 전체 목록(`skills/catalog`)은 만든 가짜 --catalog-rows 줄(기본 100000)이다. --catalog-json 을 주면 Hermes 공개 목록 파일로 대신한다(공식 줄은 뺀다).
  찾기는 낱말 앞부분 일치(영어 3자 이하는 낱말 전체, 한자·가나는 부분 일치)로 흉내만 낸다. 검색 품질은 여기서 보지 않는다.
- 검색어 풀이(`skills/terms`)는 작은 낱말표와 정해 둔 답이다. 모르는 한글을 `generate: true`로 물으면 1.5초 뒤에 답하고 기억한다.
- `clawhub/<이름>`은 전체 목록의 짧은 이름 줄이다. `/`가 없는 식별자는 Hermes가 이름 검색으로 바꾸므로 찾지 못한 것으로 답한다.
  끝 이름이 공식 스킬과 같은 외부 식별자는 Hermes처럼 공식 스킬로 답한다(가짜 목록의 `stocks`, `gif-search`).
- 나머지 경로는 docs/api-examples의 성공 예시를 그대로 돌려준다.
- `POST /__control` 에 JSON을 보내면 상태를 바꾼다:
    market(false면 장터 경로 404), scan("allow"|"block"|"fail"), install("ok"|"fail"|"no_ledger"|"disabled"), explain("ok"|"fail"),
    install_seconds, refuse(true면 모든 /api 요청의 연결을 끊음), extra_skill("분류/이름")
    catalog: "ready" 목록을 줌 | "preparing" 처음 받는 중 | "unavailable" 받지 못함 | "missing" 두 경로가 404(예전 플러그인)
        | "missing_405" 두 경로가 405(예전 플러그인을 실제 Hermes 웹앱에서 부를 때의 모양)
    catalog_version: 목록의 판(숫자). 바꾸면 앞서 준 커서가 모두 400 invalid_cursor
    catalog_next: "ok" | "fail" 커서가 있는 요청(다음 쪽)만 500
    terms: "ok" | "fail" `generate: true`가 502 | "slow" terms_seconds 초 뒤에 답함(기본 20)
    terms_forget: true면 기억한 풀이를 지움
    as_official: 공식 스킬로 바뀌어 올 외부 식별자(예: "clawhub/<이름>"). null이면 없음
- `GET /__log` 는 받은 쓰기 요청과 전체 목록·풀이 요청을 돌려준다. 키 값은 글자 수만 남긴다.
  `GET /__log?counts=1` 은 전체 목록·풀이 요청의 횟수만 돌려준다.
"""
import argparse
import base64
import bisect
import collections
import gc
import json
import pathlib
import random
import re
import threading
import time
import unicodedata
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

ROOT = pathlib.Path(__file__).resolve().parents[2]
EXAMPLES = ROOT / "docs" / "api-examples"
PLUGIN = "/api/plugins/hejo_app"
COOKIE = "hermes_session_at=tok_example_1"
AGENTS = [("atlas", "Atlas"), ("mira", "Mira"), ("nova", "Nova")]
SAMPLE = {
    "finance/stocks": "---\nname: stocks\ndescription: Look up stock prices.\n---\n\n# Stocks\n\nUse `scripts/quote.py` to read a price.\n",
    "media/gif-search": "---\nname: gif-search\ndescription: Search and download GIFs.\nrequired_environment_variables:\n"
    "  - name: EXAMPLE_GIF_KEY\n    prompt: Example GIF key\n    help: https://example.com/keys\nprerequisites:\n  commands: [curl, jq]\n---\n\n# GIF Search\n",
}
EXTERNAL = [
    {"name": "meeting-notes", "description": "Turn a meeting transcript into notes and action items.", "source": "skills-sh",
     "identifier": "skills-sh/example/skills/meeting-notes", "trust_level": "community", "repo": "example/skills", "tags": []},
    {"name": "inbox-helper", "description": "Sort an inbox and draft replies.", "source": "github",
     "identifier": "example/skills/inbox-helper", "trust_level": "community", "repo": "example/skills", "tags": []},
]
LOCK = threading.RLock()
CTL = {"market": True, "scan": "allow", "install": "ok", "explain": "ok", "install_seconds": 3, "refuse": False,
       "catalog": "ready", "catalog_version": 1, "catalog_next": "ok", "terms": "ok", "terms_seconds": 20, "as_official": None}
CHOICES = {"catalog": ("ready", "preparing", "unavailable", "missing", "missing_405"), "catalog_next": ("ok", "fail"), "terms": ("ok", "fail", "slow")}
LOG: list = []
EXTRA: dict = {}
LEDGER = {p: {} for p, _ in AGENTS}   # 직원 → 식별자 → 이름
ENV = {p: {} for p, _ in AGENTS}      # 직원 → 키 이름(값은 두지 않는다)
OWN = {p: {} for p, _ in AGENTS}
ACTIONS: dict = {}
SKILLS_DIR = None

# ---- 전체 목록 ----
ROWS: list = []        # 정해진 순서의 응답 줄
NAMES: list = []       # 줄마다 찾기용 이름과 글(소문자, 낱말 사이 빈칸 하나, 앞뒤 빈칸)
TEXTS: list = []
INDEX: dict = {}       # 낱말 → 그 낱말이 든 줄 번호
VOCAB: list = []       # INDEX의 낱말을 차례대로(앞부분 일치용)
BY_SOURCE: dict = {}   # 출처 → 줄 번호
BY_IDENT: dict = {}    # Hermes에 보내는 식별자 → 줄 번호
FOUND: collections.OrderedDict = collections.OrderedDict()   # 최근 검색 결과(다음 쪽에서 다시 찾지 않게)
WIDE = 20_000          # 넘으면 관련 순서 대신 정해진 순서
CONTROL = re.compile(r"[\x00-\x1f\x7f-\x9f\ud800-\udfff]+")
GAP = re.compile(r"[\W_]+")
HAN_KANA = re.compile(r"[\u3040-\u30ff\u3400-\u9fff]")
HANGUL = re.compile(r"[가-힣ㄱ-ㅎㅏ-ㅣ]")
# 공식을 뺀 실제 비율(handoff 1절). clawhub가 나머지를 채운다.
SHARES = {"skills.sh": 17951 / 109171, "github": 1260 / 109171, "lobehub": 505 / 109171, "browse-sh": 479 / 109171}
TOPICS = """youtube video podcast music audio image photo logo design slide chart spreadsheet excel csv pdf document email inbox calendar meeting
notes task project news blog seo translation language weather map travel trip hotel flight recipe cooking diet fitness health sleep stock finance
budget invoice tax contract estate rental property shopping price order inventory customer sales marketing survey resume interview career study
exam math science history book paper research database sql api docker kubernetes server network security backup test code python swift web browser
mobile game chat voice home garden pet car""".split()
TOOLS = """summary writer reader finder helper maker editor planner tracker checker cleaner converter merger splitter exporter importer
analyzer report review alert monitor search sync builder runner template guide coach assistant archive""".split()
KINDS = """daily weekly monthly quick simple smart tiny local offline team personal family student teacher office startup agency korean english
japanese chinese global visual silent secure shared private public modern classic advanced basic batch live auto guided""".split()
SENTENCES = ["Turn {a} data into a clear {b}.", "Use this skill when the user asks about {a}.", "Works with {a} and {c} files without extra setup.",
             "An AI helper for {a} work.", "Collects {c} details, checks them, and writes a short {b}.", "Runs a local script and keeps the original file.",
             "Good for people who repeat the same {a} steps every day.", "Supports several output formats.", "Asks before it changes anything.",
             "Triggers on requests such as making a {a} {b} or comparing {c} results."]
FOREIGN = {
    "zh": (["视频", "表格", "股票", "旅行", "菜谱", "新闻", "邮件", "会议", "图片", "翻译", "天气", "合同", "发票", "数据库", "音乐"],
           ["助手", "总结", "分析工具", "生成器", "管理", "查询", "自动化"], "{a}{b},帮助用户快速处理{a}相关的工作。", "支持多种格式,输出清晰的结果。"),
    "ja": (["動画", "表計算", "株価", "旅行", "レシピ", "ニュース", "メール", "議事録", "画像", "翻訳", "天気", "請求書"],
           ["まとめ", "作成ツール", "アシスタント", "分析", "検索"], "{a}の{b}を手伝うスキルです。", "結果をわかりやすくまとめます。"),
}
# 화면이 깨지기 쉬운 줄은 줄 수와 관계없이 언제나 앞에서 넣는다.
SPECIAL = [
    {"identifier": "example/skills/video-notes", "name": "video-notes", "description": "Turn a YouTube video into short meeting-style notes.",
     "source": "github", "trust_level": "trusted", "repo": "example/skills"},
    {"identifier": "example-youtube-summary", "name": "youtube-summary", "description": "Summarize any YouTube transcript in plain words.", "source": "clawhub"},
    *({"identifier": f"example-weekly-report-{i}", "name": "Weekly Report", "description": f"Write a weekly report from your notes. Variant {i}.",
       "source": "clawhub"} for i in range(1, 6)),
    {"identifier": "skills-sh/example/skills/weekly-report", "name": "Weekly Report", "description": "Indexed by skills.sh from example/skills",
     "source": "skills.sh", "repo": "example/skills"},
    {"identifier": "example-long-name", "name": "a very long skill name that keeps going " * 8, "description": "The name is very long.", "source": "clawhub"},
    {"identifier": "example-long-word", "name": "averylongskillnamewithoutspaces" * 8, "description": "averylongdescriptionwithoutspaces" * 20, "source": "clawhub"},
    {"identifier": "example-long-text", "name": "long-text", "description": "This description keeps going and going. " * 20, "source": "clawhub"},
    {"identifier": "example-no-text", "name": "no-text", "description": "", "source": "clawhub"},
    {"identifier": "example-emoji", "name": "🎬 Emoji Video", "description": "An emoji comes first in the name.", "source": "clawhub"},
    {"identifier": "example-self-builtin", "name": "self-builtin", "description": "Claims to be builtin.", "source": "clawhub", "trust_level": "builtin"},
    {"identifier": "example-ko-estate", "name": "부동산 매물 정리", "description": "부동산을 찾아 표로 정리합니다.", "source": "clawhub"},
    {"identifier": "example-ko-news", "name": "korean-news", "description": "한국 뉴스를 짧게 요약합니다.", "source": "clawhub"},
    {"identifier": "stocks", "name": "stocks", "description": "Same tail name as an official skill.", "source": "clawhub"},
    {"identifier": "example-1/skills/gif-search", "name": "gif-search", "description": "Same tail name as an official skill.", "source": "github",
     "repo": "example-1/skills"},
]

# ---- 검색어 풀이 ----
WORDS = {
    "유튜브": ["youtube"], "영상": ["video"], "엑셀": ["excel", "spreadsheet", "xlsx"], "주식": ["stock", "finance"], "부동산": ["real estate", "estate", "property"],
    "매물": ["listing", "property", "rental"], "여행": ["travel", "trip"], "일정": ["calendar", "planner", "schedule"], "요리": ["cooking", "recipe"],
    "레시피": ["recipe"], "뉴스": ["news"], "이메일": ["email", "inbox"], "메일": ["email", "inbox"], "피디에프": ["pdf"], "합치기": ["merge", "merger"],
    "회의록": ["meeting", "minutes"], "요약": ["summary", "summarize"], "이미지": ["image", "photo"], "그림": ["image", "drawing"],
    "만들기": ["maker", "create", "builder"], "번역": ["translation", "translate"], "날씨": ["weather"], "음악": ["music"], "세금": ["tax"],
    "분석": ["analyzer", "analysis"], "정리": ["cleaner", "organize"], "가계부": ["budget"], "카카오톡": ["kakaotalk", "kakao"],
}
STOP = set("관련 관련된 관련한 대한 위한 스킬 스킬들 기능 추천 추천해줘 찾아줘 보여줘 알려줘 있어 있나 없나 좀 해주는 하는 쓰는 쓸 수 있는".split())
ENDINGS = sorted("관련된스킬 관련스킬 관련된 관련 스킬 해주는 하는 추천 찾아줘 을 를 이 가 은 는 에 에서 으로 로 의 와 과 도 용".split(), key=len, reverse=True)
AI_WORDS = {"블렌더": ["blender"], "강좌": ["tutorial", "course"], "강아지": ["dog", "pet"], "자동차": ["car", "vehicle"], "운동": ["fitness", "workout"]}
AI_OTHER = ["assistant", "helper"]   # 정해 둔 답에 없는 말
SAVED: dict = {}


def plain(text):
    return f" {GAP.sub(' ', text.lower()).strip()} "


def hub_ident(row):
    return "clawhub/" + row["identifier"] if row["source"] == "clawhub" and "/" not in row["identifier"] else row["identifier"]


def fake_rows(total):
    rng = random.Random(20261224)
    yield from SPECIAL[:total]
    rest = max(0, total - len(SPECIAL))
    counts = {source: round(rest * share) for source, share in SHARES.items()}
    counts["clawhub"] = rest - sum(counts.values())
    serial = 0
    for source, count in counts.items():
        for _ in range(count):
            serial += 1
            a, c = rng.choice(TOPICS), rng.choice(TOPICS)
            b = rng.choice(TOOLS)
            words = [a, b] if rng.random() < 0.06 else [rng.choice(KINDS), a, b] if rng.random() < 0.4 else [rng.choice(KINDS), a, c, b]
            slug = "-".join(words)
            name = slug if rng.random() < 0.6 else " ".join(words).title()
            # 영어 설명의 길이는 실제 분포(10·50·90·99% 자리가 45·156·299·500자)에 맞춘다. 한자·가나는 그 3분의 1이다.
            spot = rng.random()
            size = next(int(lo + (hi - lo) * (spot - p) / (q - p)) for p, q, lo, hi in
                        ((0, .1, 12, 45), (.1, .5, 45, 156), (.5, .9, 156, 299), (.9, 1.01, 299, 520)) if spot < q)
            text = ""
            if source in ("clawhub", "lobehub") and rng.random() < 0.34:
                topics, kinds, first, more = FOREIGN["zh" if rng.random() < 0.85 else "ja"]
                fa, fb = rng.choice(topics), rng.choice(kinds)
                if rng.random() < 0.5:
                    name = fa + fb
                text = first.format(a=fa, b=fb)
                while len(text) < size // 3:
                    text += more
            elif rng.random() > 0.02:
                for line in rng.sample(SENTENCES, len(SENTENCES)):
                    if len(text) >= size:
                        break
                    text += line.format(a=a, b=b, c=c) + " "
                text = text[:max(size, 12)].strip()
            owner = f"example-{rng.randrange(1, 400)}/skills"
            row = {"name": name, "description": text, "source": source, "trust_level": "community", "repo": None}
            if source == "skills.sh":
                row.update(identifier=f"skills-sh/{owner}/{slug}-{serial}", description=f"Indexed by skills.sh from {owner}", repo=owner,
                           trust_level="trusted" if rng.random() < 0.0052 else "community")
            elif source == "github":
                row.update(identifier=f"{owner}/{slug}-{serial}", repo=owner, trust_level="trusted" if rng.random() < 0.53 else "community")
            elif source == "browse-sh":
                row["identifier"] = f"browse-sh/example.com/{slug}-{serial}"
            else:
                row["identifier"] = ("lobehub/" if source == "lobehub" else "") + f"{slug}-{serial}"
            yield row


def load_catalog(raw_rows):
    """만든 줄과 실제 목록 파일이 같은 정리(계약 6절)를 지난다."""
    seen, rows = set(), []
    for raw in raw_rows:
        ident = raw.get("identifier") if isinstance(raw, dict) else None
        if not isinstance(ident, str) or not ident or len(ident) > 512 or ident in seen or raw.get("source") == "official":
            continue
        seen.add(ident)
        name, text = (CONTROL.sub(" ", raw.get(k) or "").strip() for k in ("name", "description"))
        row = {"identifier": ident, "name": name[:200].strip() or ident[:200], "description": "" if text.startswith("Indexed by skills.sh from") else text[:500].strip(),
               "source": raw.get("source") or "unknown", "trust_level": "trusted" if raw.get("trust_level") == "trusted" else "community", "repo": raw.get("repo") or None}
        tags = " ".join(t for t in raw.get("tags") or [] if isinstance(t, str))
        rows.append(((row["trust_level"] != "trusted", not row["description"], not re.match("[a-z가-힣]", row["name"].lower()), row["name"].lower(), ident), row, tags))
    rows.sort(key=lambda r: r[0])
    for i, (_, row, tags) in enumerate(rows):
        ROWS.append(row)
        NAMES.append(plain(row["name"]))
        TEXTS.append(plain(f"{row['name']} {row['description']} {row['identifier']} {tags}"))
        BY_SOURCE.setdefault(row["source"], []).append(i)
        BY_IDENT[hub_ident(row)] = i
        for word in set(TEXTS[i].split()):
            INDEX.setdefault(word, []).append(i)
    VOCAB.extend(sorted(INDEX))


def needle(word):
    """찾을 글. 글자나 숫자가 없으면 빈 글이다."""
    body = plain(CONTROL.sub(" ", word)).strip()
    if not body or HAN_KANA.search(body):
        return body
    return f" {body} " if body.isascii() and len(body) <= 3 else f" {body}"


def having(word):
    """needle이 든 줄 번호의 집합"""
    parts, found = word.split(), None
    for n, part in enumerate(parts):
        if HAN_KANA.search(part):
            words = [w for w in VOCAB if part in w]
        elif n < len(parts) - 1 or word.endswith(" "):
            words = [part] if part in INDEX else []
        else:
            words = VOCAB[bisect.bisect_left(VOCAB, part):bisect.bisect_left(VOCAB, part + "\U0010ffff")]
        rows = set().union(*(INDEX[w] for w in words))
        found = rows if found is None else found & rows
    return found if len(parts) == 1 else {i for i in found if word in TEXTS[i]}


def search(groups, source):
    """(줄 번호들, match)"""
    pool = range(len(ROWS)) if source is None else BY_SOURCE.get(source, [])
    if not groups:
        return pool, None
    key = json.dumps([groups, source])
    with LOCK:
        if key in FOUND:
            FOUND.move_to_end(key)
            return FOUND[key]
    wanted = [n for n in ([w for w in map(needle, g) if w] for g in groups) if n]
    sets = [set().union(*map(having, needles)) for needles in wanted]
    hits, match = sorted(set.intersection(*sets).intersection(pool)) if sets else [], "all"
    if not hits and len(sets) > 1:
        hits, match = sorted(set().union(*sets).intersection(pool)), "any"
    if len(hits) <= WIDE:   # 이름에 맞은 묶음이 많은 줄 먼저, 나머지는 정해진 순서
        hits.sort(key=lambda i: -sum(any(w in NAMES[i] for w in needles) for needles in wanted))
    with LOCK:
        FOUND[key] = (hits, match)
        if len(FOUND) > 32:
            FOUND.popitem(last=False)
    return hits, match


def catalog_problem(body):
    """요청이 계약과 다르면 (이유, 칸)."""
    if not isinstance(body, dict) or set(body) != {"groups", "source", "cursor", "limit"}:
        return "네 필드가 모두 있어야 하고 모르는 필드는 받지 않습니다.", "body"
    groups, limit = body["groups"], body["limit"]
    if not isinstance(groups, list) or len(groups) > 6:
        return "낱말 묶음은 6개까지입니다.", "groups"
    if any(not isinstance(g, list) or not 1 <= len(g) <= 8 or any(not isinstance(w, str) or not 1 <= len(w) <= 64 for w in g) for g in groups):
        return "묶음마다 낱말은 1~8개, 낱말은 1~64자여야 합니다.", "groups"
    if type(limit) is not int or not 1 <= limit <= 100:
        return "limit은 1~100이어야 합니다.", "limit"
    return next((("글이거나 null이어야 합니다.", k) for k in ("source", "cursor") if not isinstance(body[k], str | None)), None)


def catalog_page(body):
    """(상태 코드, 응답)"""
    problem = catalog_problem(body)
    if problem:
        return 400, {"error": {"code": "invalid_request", "message": problem[0], "details": {"field": problem[1]}}}
    state = CTL["catalog"]
    if state != "ready":
        return 200, {**example("plugin/skills-catalog-preparing.json")["response"], "state": state, "refreshing": state == "preparing"}
    # 커서는 [판, 조건, 다음 자리]다. 앱에는 불투명하다.
    stamp = [CTL["catalog_version"], zlib.crc32(json.dumps([body["groups"], body["source"]]).encode())]
    offset = 0
    if body["cursor"] is not None:
        try:
            *bound, offset = json.loads(base64.urlsafe_b64decode(body["cursor"]))
        except (ValueError, TypeError):
            bound = None
        if bound != stamp or type(offset) is not int or offset < 1:
            return 400, example("plugin/skills-catalog-invalid-cursor.json")["response"]
        if CTL["catalog_next"] == "fail":
            return 500, {"error": {"code": "internal_error", "message": "다음 쪽을 읽지 못했습니다."}}
    hits, match = search(body["groups"], body["source"])
    end = offset + body["limit"]
    return 200, {"state": "ready", "refreshing": False, "generated_at": "2026-12-24T03:00:00+00:00", "items": [ROWS[i] for i in hits[offset:end]],
                 "total": len(hits), "next": base64.urlsafe_b64encode(json.dumps([*stamp, end]).encode()).decode() if end < len(hits) else None, "match": match,
                 "sources": [{"id": s, "count": len(r)} for s, r in sorted(BY_SOURCE.items(), key=lambda p: (-len(p[1]), p[0]))]}


def split_query(query):
    """(묶음들, 모르는 한글 낱말들)"""
    groups, unknown = [], []
    for token in unicodedata.normalize("NFC", CONTROL.sub(" ", query)).lower().split():
        token = token.strip("?!.,~…")
        if token not in WORDS:
            if token in STOP or not token:
                continue
            token = next((token[:-len(e)] for e in ENDINGS if token.endswith(e) and token[:-len(e)] in WORDS), token)
        group = [token[:64], *WORDS.get(token, [])]
        if group in groups:
            continue
        groups.append(group)
        if token not in WORDS and HANGUL.search(token):
            unknown.append(group[0])
    if len(groups) > 6:   # 풀린 묶음 먼저, 나머지는 쓴 순서로 채운다
        kept = sorted(range(len(groups)), key=lambda i: len(groups[i]) == 1)[:6]
        groups = [groups[i] for i in sorted(kept)]
    return groups, unknown


def terms(body):
    """(상태 코드, 응답)"""
    if not isinstance(body, dict) or set(body) != {"query", "generate"} or type(body["generate"]) is not bool:
        return 400, {"error": {"code": "invalid_request", "message": "query와 generate만 받습니다.", "details": {"field": "body"}}}
    query = body["query"]
    if not isinstance(query, str) or not query.strip() or len(query) > 200:
        return 400, example("plugin/skills-terms-invalid.json")["response"]
    groups, unknown = split_query(query)
    if not unknown:
        return 200, {"groups": groups, "origin": "words", "complete": True}
    key = json.dumps(groups)
    if key in SAVED:
        return 200, {"groups": SAVED[key], "origin": "saved", "complete": True}
    if not body["generate"]:
        return 200, {"groups": groups, "origin": "words", "complete": False}
    mode = CTL["terms"]
    time.sleep(CTL["terms_seconds"] if mode == "slow" else 1.5)
    if mode == "fail":
        return 502, example("plugin/skills-terms-failed.json")["response"]
    SAVED[key] = [[g[0], *AI_WORDS.get(g[0], AI_OTHER)] if g[0] in unknown else g for g in groups]
    return 200, {"groups": SAVED[key], "origin": "ai", "complete": True}


def example(rel):
    return json.loads((EXAMPLES / rel).read_text(encoding="utf-8"))


def front(text, key):
    match = re.search(rf"^{key}:\s*(.+)$", text, re.M)
    return match.group(1).strip().strip("\"'") if match else ""


def catalog():
    found = {}
    if SKILLS_DIR:
        for path in sorted(SKILLS_DIR.rglob("SKILL.md")):
            found[path.parent.relative_to(SKILLS_DIR).as_posix()] = path.read_text(encoding="utf-8", errors="replace")
    else:
        found.update(SAMPLE)
    found.update(EXTRA)
    return {"official/" + rel: text for rel, text in found.items()}


def official_row(ident, text, profile):
    return {"name": front(text, "name") or ident.rsplit("/", 1)[-1], "description": front(text, "description"), "source": "official",
            "identifier": ident, "trust_level": "builtin", "repo": None, "tags": [], "category": ident.split("/")[1],
            "installed": ident in LEDGER[profile]}


def lookup(ident):
    official = catalog()
    if ident not in official and "/" in ident:
        same = next((i for i in sorted(official) if i.rsplit("/", 1)[-1] == ident.rsplit("/", 1)[-1]), None)
        ident = same or (min(official) if official and ident == CTL["as_official"] else ident)
    text = official.get(ident)
    if text is not None:
        return official_row(ident, text, AGENTS[0][0]), text
    row = next((r for r in EXTERNAL if r["identifier"] == ident), None)
    if row is None and ident in BY_IDENT:
        row = {**ROWS[BY_IDENT[ident]], "tags": []}
        row["description"] = row["description"] or f"Instructions for {row['name']}."   # 목록에 없던 설명이 원문에는 있다
    if row is None:
        return None, ""
    return row, f"---\nname: {row['name']}\ndescription: {row['description']}\n---\n\n# {row['name']}\n\n{row['description']}\n"


def skills_of(profile):
    rows = [{"name": n, "description": d, "category": None, "locked": False, "enabled": True, "usage": 0, "provenance": "bundled"}
            for n, d in (("ascii-video", "Make ASCII videos."), ("obsidian", "Read and write notes in Obsidian."))]
    return rows + list(OWN[profile].values())


def finish(name):
    with LOCK:
        act = ACTIONS[name]
        if act["done"] or time.time() < act["ends"]:
            return
        act["done"] = True
        profile, kind = act["profile"], act["kind"]
        if kind == "install":
            row, text = lookup(act["target"])
            mode = act["mode"] if row else "fail"
            act["code"] = 1 if mode == "fail" else 0
            act["lines"].append("Error: download failed" if mode == "fail" else "Installed")
            if mode in ("ok", "disabled"):
                LEDGER[profile][row["identifier"] if row["source"] == "official" else act["target"]] = row["name"]
                OWN[profile][row["name"]] = {"name": row["name"], "description": row["description"], "category": row.get("category"),
                                             "locked": False, "enabled": mode == "ok", "usage": 0, "provenance": "hub", "content": text}
        elif kind == "uninstall":
            act["code"] = 0
            OWN[profile].pop(act["target"], None)
            for ident in [i for i, n in LEDGER[profile].items() if n == act["target"]]:
                del LEDGER[profile][ident]
        else:
            act["code"] = 0


def start(kind, target, profile):
    with LOCK:
        name = "skills-update" if kind == "update" else f"skills-{kind}-{re.sub('[^a-z0-9]+', '-', target.lower())}-{profile}"
        ACTIONS[name] = {"kind": kind, "target": target, "profile": profile, "pid": 4000 + len(ACTIONS), "done": False, "code": None,
                         "ends": time.time() + CTL["install_seconds"], "mode": CTL["install"], "lines": ["Fetching: " + target]}
        return {"ok": True, "pid": ACTIONS[name]["pid"], "name": name}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True   # 머리와 본문을 따로 보내므로, 켜 두면 응답 시간에 기다림이 섞일 수 있다

    def log_message(self, *args):
        pass

    def reply(self, status, payload, headers=()):
        raw = json.dumps(payload, ensure_ascii=False).encode("utf-8", "replace")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        for key, value in headers:
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PUT(self):
        self.route("PUT")

    def do_DELETE(self):
        self.route("DELETE")

    def do_PATCH(self):
        self.route("PATCH")

    def route(self, method):
        url = urlparse(self.path)
        path, query = unquote(url.path), {k: v[-1] for k, v in parse_qs(url.query).items()}
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(raw) if raw else {}
        if path == "/__control":
            wrong = [k for k, allowed in CHOICES.items() if k in body and body[k] not in allowed]
            if wrong:
                return self.reply(400, {"detail": f"모르는 상태: {', '.join(wrong)}"})
            with LOCK:
                extra = body.pop("extra_skill", None)
                if extra:
                    EXTRA[extra] = f"---\nname: {extra.split('/')[-1]}\ndescription: A brand new skill.\n---\n\n# New\n"
                if body.pop("terms_forget", False):
                    SAVED.clear()
                CTL.update(body)
            return self.reply(200, CTL)
        if path == "/__log" and query.get("counts"):
            pages, asked = ([e["body"] for e in list(LOG) if e["path"] == PLUGIN + "/skills/" + k] for k in ("catalog", "terms"))
            return self.reply(200, {"catalog": len(pages), "catalog_next": sum(bool(b.get("cursor")) for b in pages),
                                    "terms": len(asked), "terms_generate": sum(b.get("generate") is True for b in asked)})
        if path == "/__log":
            return self.reply(200, LOG)
        if CTL["refuse"] and path.startswith("/api"):
            self.close_connection = True
            return self.connection.close()
        if method != "GET":
            shown = {k: (f"<{len(v)}자>" if k == "value" else v) for k, v in body.items()} if isinstance(body, dict) else body
            LOG.append({"method": method, "path": path, "body": shown})
        if path == "/api/status":
            return self.reply(200, example("hermes/status-gated.json")["response"])
        if path == "/api/auth/providers":
            return self.reply(200, example("hermes/auth-providers-ok.json")["response"])
        if path == "/auth/password-login":
            ok = body.get("username") == "user@example.com" and body.get("password") == "pw_example_1"
            cookies = [("Set-Cookie", c) for c in example("hermes/auth-password-login-ok.json")["response_headers"]["Set-Cookie"]]
            return self.reply(200 if ok else 401, {"ok": True, "next": "/"} if ok else {"detail": "Invalid credentials"}, cookies if ok else ())
        if COOKIE not in (self.headers.get("Cookie") or ""):
            return self.reply(401, {"error": "unauthenticated", "detail": "Unauthorized", "reason": "no_cookie", "login_url": "/login"})
        if path == "/api/auth/me":
            return self.reply(200, example("hermes/auth-me-ok.json")["response"])
        if path.startswith(PLUGIN):
            return self.plugin(method, path[len(PLUGIN):], query, body)
        return self.hermes(method, path, query, body)

    def hermes(self, method, path, query, body):
        profile = body.get("profile") or query.get("profile") or AGENTS[0][0]
        if profile not in LEDGER:
            return self.reply(404, {"detail": f"Profile '{profile}' does not exist."})
        if path.startswith("/api/skills/hub") and not CTL["market"]:
            return self.reply(404, {"detail": "Not Found"})
        if path == "/api/skills/hub/official":
            return self.reply(200, {"skills": [official_row(i, t, profile) for i, t in sorted(catalog().items())]})
        if path == "/api/skills/hub/sources":
            return self.reply(200, {"index_available": True, "featured": [], "sources": [
                {"id": "official", "label": "Official catalog", "searchable": True}, {"id": "skills-sh", "label": "skills.sh", "searchable": True},
                {"id": "github", "label": "GitHub", "rate_limited": True, "searchable": True}, {"id": "clawhub", "label": "ClawHub", "searchable": True}],
                "installed": {i: {"name": n, "trust_level": "builtin" if i.startswith("official/") else "community", "scan_verdict": "safe"}
                              for i, n in LEDGER[profile].items()}})
        if path == "/api/skills/hub/search":
            q, source = query.get("q", "").lower(), query.get("source", "all")
            hits = [r for r in EXTERNAL if (source in ("all", r["source"])) and q in (r["name"] + r["description"]).lower()]
            return self.reply(200, {"results": hits, "source_counts": {}, "timed_out": ["lobehub"], "installed": {}})
        if path == "/api/skills/hub/preview":
            row, text = lookup(query.get("identifier", ""))
            if row is None:
                return self.reply(404, {"detail": "Skill not found: " + query.get("identifier", "")})
            return self.reply(200, {**{k: row[k] for k in ("name", "description", "source", "identifier", "trust_level", "repo", "tags")},
                                    "skill_md": text, "files": ["SKILL.md"]})
        if path == "/api/skills/hub/scan":
            time.sleep(0.6)
            if CTL["scan"] == "fail":
                return self.reply(502, {"detail": "Hub scan failed: timeout"})
            row, _ = lookup(query.get("identifier", ""))
            if row is None:
                return self.reply(404, {"detail": "Skill not found: " + query.get("identifier", "")})
            name = "skills-scan-blocked" if CTL["scan"] == "block" else "skills-scan-ok"
            found = {**example(f"hermes/{name}.json")["response"], **{k: row[k] for k in ("name", "identifier", "source", "trust_level")}}
            if CTL["scan"] != "block":
                found["policy_reason"] = f"Allowed ({row['trust_level']} source, safe verdict)"
            return self.reply(200, found)
        if path == "/api/skills/hub/install":
            return self.reply(200, start("install", body["identifier"], profile))
        if path == "/api/skills/hub/uninstall":
            return self.reply(200, start("uninstall", body["name"], profile))
        if path == "/api/skills/hub/update":
            return self.reply(200, start("update", "all", profile))
        if path == "/api/skills/hub/updates":
            return self.reply(200, {"updates": []})
        match = re.fullmatch(r"/api/actions/([^/]+)/status", path)
        if match and match.group(1) in ACTIONS:
            finish(match.group(1))
            act = ACTIONS[match.group(1)]
            return self.reply(200, {"name": match.group(1), "running": not act["done"], "exit_code": act["code"], "pid": act["pid"], "lines": act["lines"]})
        if path == "/api/skills" and method == "GET":
            return self.reply(200, [{k: v for k, v in r.items() if k != "content"} for r in skills_of(profile)])
        if path == "/api/skills" and method == "POST":
            if any(r["name"] == body["name"] for r in skills_of(profile)):
                return self.reply(400, {"detail": f"A skill named '{body['name']}' already exists."})
            OWN[profile][body["name"]] = {"name": body["name"], "description": front(body["content"], "description"), "category": body.get("category"),
                                          "locked": False, "enabled": True, "usage": 0, "provenance": "agent", "content": body["content"]}
            return self.reply(200, {"success": True})
        if path == "/api/skills/content":
            name = query.get("name") or body.get("name")
            row = next((r for r in skills_of(profile) if r["name"] == name), None)
            if row is None:
                return self.reply(404, {"detail": f"Skill '{name}' not found."})
            if method == "PUT":
                OWN[profile][name] = {**row, "content": body["content"]}
                return self.reply(200, {"success": True})
            return self.reply(200, {"name": name, "content": row.get("content") or f"---\nname: {name}\ndescription: {row['description']}\n---\n\n# {name}\n"})
        if path == "/api/skills/lock":
            row = next((r for r in skills_of(profile) if r["name"] == body["name"]), None)
            if row is None:
                return self.reply(404, {"detail": "not found"})
            OWN[profile][body["name"]] = {**row, "locked": body["locked"]}
            return self.reply(200, {"ok": True, "name": body["name"], "locked": body["locked"]})
        if path == "/api/env":
            if method == "PUT":
                ENV[profile][body["key"]] = True
                return self.reply(200, {"ok": True, "key": body["key"]})
            if method == "GET":
                row = example("hermes/skills-env-ok.json")["response"]["EXAMPLE_API_KEY"]
                return self.reply(200, {**{k: {**row, "is_set": True, "category": "custom", "custom": True} for k in ENV[profile]}, "OPENAI_API_KEY": {**row, "provider": "openai", "category": "provider"}})
        if path == "/api/messaging/platforms":
            return self.reply(200, example("hermes/skills-messaging-platforms-ok.json")["response"])
        return self.reply(404, {"detail": "Not Found"})

    def plugin(self, method, path, query, body):
        ok = lambda name: self.reply(200, example(f"plugin/{name}.json")["response"])  # noqa: E731
        if path == "/health":
            return ok("health-ok")
        if path == "/projects" and method == "GET":
            data = example("plugin/projects-list-ok.json")["response"]
            data["page"].update(after=None)
            return self.reply(200, data)
        if path == "/agents":
            return self.reply(200, {"items": [{"profile": p, "display_name": n, "role": None, "avatar_version": None} for p, n in AGENTS]})
        match = re.fullmatch(r"/agents/([^/]+)/config", path)
        if match:
            data = example("plugin/agent-config-get-ok.json")["response"]
            data["profile"] = match.group(1)
            data["toolsets"].append({"name": "skills", "enabled": True, "configured": True, "description": "익힌 요령을 찾아 쓰기"})
            data["skills"] = [{"name": r["name"], "enabled": r["enabled"]} for r in skills_of(match.group(1))]
            return self.reply(200, data)
        match = re.fullmatch(r"/agents/([^/]+)/skills/([^/]+)", path)
        if match:
            row = next(r for r in skills_of(match.group(1)) if r["name"] == match.group(2))
            OWN[match.group(1)][row["name"]] = {**row, "enabled": body["enabled"]}
            return self.reply(200, {"name": row["name"], "enabled": body["enabled"]})
        if method == "POST" and path in ("/skills/catalog", "/skills/terms"):
            if CTL["catalog"] == "missing":
                return self.reply(404, {"detail": "Not Found"})
            if CTL["catalog"] == "missing_405":
                return self.reply(405, {"detail": "Method Not Allowed"})
            return self.reply(*(catalog_page if path == "/skills/catalog" else terms)(body))
        if path == "/skills/requirements":
            text = body["skill_md"]
            names = re.findall(r"^\s+- name:\s*([A-Z][A-Z0-9_]+)", text.split("\n---", 1)[0], re.M)
            commands = re.search(r"commands:\s*\[([^\]]*)\]", text)
            return self.reply(200, {"keys": [{"name": n, "prompt": n, "help": "https://example.com/keys", "optional": False, "blocked": None} for n in names],
                                    "commands": [c.strip() for c in commands.group(1).split(",")] if commands else []})
        if path == "/skills/explain":
            if not body["generate"]:
                return self.reply(200, {"explanation": None, "origin": None, "reason": None})
            time.sleep(1.5)
            if CTL["explain"] == "fail":
                return self.reply(502, example("plugin/skills-explain-failed.json")["response"])
            return ok("skills-explain-ok" if body["identifier"].startswith("skills-sh/") else "skills-explain-not-public")
        if path == "/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            try:
                while not CTL["refuse"]:
                    self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
                    time.sleep(5)
            except OSError:
                pass
            self.close_connection = True
            return None
        canned = {"/summary": "summary-ok", "/head": "head-get-unassigned", "/settings": "workspace-settings-get-ok", "/app/release": None}
        if method == "GET" and canned.get(path):
            return ok(canned[path])
        if method == "GET" and (path.endswith("/topics") or path.endswith("/messages") or path in ("/pending", "/topics")):
            return self.reply(200, {"items": [], "page": {"limit": 30, "before": None, "after": None, "bytes_capped": False}})
        if path == "/finance":
            return ok("finance-ok")
        return self.reply(404, {"error": {"code": "not_found", "message": "시험 서버에 없는 경로입니다."}})


def main():
    global SKILLS_DIR
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--skills", type=pathlib.Path)
    parser.add_argument("--catalog-rows", type=int, default=100_000)
    parser.add_argument("--catalog-json", type=pathlib.Path)
    args = parser.parse_args()
    SKILLS_DIR = args.skills
    load_catalog(json.loads(args.catalog_json.read_text(encoding="utf-8"))["skills"] if args.catalog_json else fake_rows(args.catalog_rows))
    gc.collect()
    gc.freeze()   # 큰 목록을 쓰레기 수집이 되풀이해 훑으면 응답이 가끔 늦어진다
    print(f"전체 목록 {len(ROWS)}줄 준비됨", flush=True)
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()


if __name__ == "__main__":
    main()
