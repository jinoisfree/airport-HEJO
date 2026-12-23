# 쉬운 설명 185개 원문 대조 기록

설명을 쓰지 않은 검토자 4명이 `SKILL.md` 전문(긴 코드 블록은 앞 6줄)과 대조했다. 고침은 모두 반영했다. 이어서 title·does·uses·needs에 남은 'AI'를 '인공지능'으로 맞추고(제품 이름 제외), 화면 낱말에 맞춰 '열쇠'를 '키'로 바꿨다.

## 1묶음 (`ko-1.json`, 47개)

| 스킬 | 판정 | 근거 |
| --- | --- | --- |
| official/autonomous-ai-agents/agent-merge-conflict-arbiter | 맞음 | Prerequisites: 저장소와 양쪽 intent sources |
| official/autonomous-ai-agents/antigravity-cli | 맞음 | Prerequisites "No env vars or API keys required", 브라우저 Google 로그인 |
| official/autonomous-ai-agents/blackbox | 고침 | Rules 6 "Credits cost money", 여러 모델이면 더 빨리 소모 - 비용 빠짐 |
| official/autonomous-ai-agents/dynamic-workflow | 맞음 | Prerequisites delegate_task, Cost "multiplies linearly" |
| official/autonomous-ai-agents/grok | 고침 | Pitfalls 5 "--always-approve is the autonomous-build switch" - 묻지 않고 실행 빠짐 |
| official/autonomous-ai-agents/opencode | 맞음 | Prerequisites: opencode auth login 또는 provider env vars |
| official/autonomous-ai-agents/openhands | 맞음 | platforms linux·macos, Python 3.12+와 uv, headless "Auto-approves all actions" |
| official/blockchain/evm | 맞음 | "Read-only", "No API key needed", CoinGecko rate-limited |
| official/blockchain/hyperliquid | 맞음 | "Read-only — no API key, no signing, no order placement" |
| official/blockchain/solana | 맞음 | "No API key needed", 8 commands, CoinGecko rate-limits |
| official/communication/one-three-one-rule | 맞음 | Procedure: Problem·Options 3·Recommendation·Implementation Plan |
| official/creative/ai-presenter-video | 고침 | Paid-generation consent "remote_upload_approved" - 사진을 바깥 서비스로 올림 빠짐 |
| official/creative/anatomy | 맞음 | "only Node built-ins", Browser: "Building a figure needs no browser" |
| official/creative/archify | 맞음 | Prerequisites: Node.js 18+, "~200 files (~8 MB)", 9-check |
| official/creative/ascii-art | 맞음 | "no API keys required", 도구별 Setup |
| official/creative/auteur | 맞음 | Prerequisites: Node 18+, Playwright, ffmpeg optional, image_generate |
| official/creative/baoyu-article-illustrator | 맞음 | Step 6 image_generate, Types 표 |
| official/creative/baoyu-comic | 맞음 | Step 7 image_generate, characters.md 글 묘사 |
| official/creative/brag | 고침 | Prerequisites "Set GITHUB_TOKEN or sign in with the gh CLI first" - 설치 준비물 빠짐 |
| official/creative/brag-slim | 맞음 | Prerequisites "No fixed toolchain… FFmpeg… headless browser", Opus 5.5용 |
| official/creative/comfyui | 맞음 | Step 0 Local vs Cloud: "paid subscription required", VRAM 요건 |
| official/creative/concept-diagrams | 맞음 | dependencies [], "single self-contained HTML file", Flat |
| official/creative/creative-ideation | 맞음 | Operating rules 2·5, requires_toolsets [] |
| official/creative/design-md | 맞음 | lint / diff / export는 npx @google/design.md(Node) |
| official/creative/draw-your-font | 맞음 | required_commands node·npx, "never leaves the machine", 실제 파일 필요 |
| official/creative/dream-loop | 고침 | 3. Time budget "may consume a lot of tokens" - 비용 경고 빠짐 |
| official/creative/excalidraw | 맞음 | Uploading: cryptography 필요, 공유 주소는 선택 |
| official/creative/heartmula | 맞음 | Hardware Requirements 8GB VRAM, CPU "30-60+ minutes", Python 3.10 |
| official/creative/hyperframes | 고침 | Setup "Verifies Node.js >= 22", CLI 전역 설치와 chrome-headless-shell 내려받기 - 판 번호 빠짐 |
| official/creative/impeccable | 맞음 | Catalog stub, 23 sub-commands, 61-rule detector "no LLM or API key" |
| official/creative/ip-as-logo | 맞음 | Procedure 4: 세 방향 제안 뒤 여섯 장, image_generate 필요 |
| official/creative/kanban-video-orchestrator | 고침 | Step 4 "Creates each Hermes profile via hermes profile create --clone" - 새 직원 생성 빠짐 |
| official/creative/meme-generation | 맞음 | "~100 popular imgflip templates", Pillow text overlay |
| official/creative/mono-color | 맞음 | Prerequisites: image_generate 없으면 "deliver prompt-only" |
| official/creative/pixel-art | 맞음 | Dependencies: Pillow, ffmpeg는 video만 |
| official/creative/pretext | 맞음 | Stack: esm.sh CDN, "Single self-contained HTML file" |
| official/creative/simple-english | 맞음 | ASD-STE100, Check mode, Untouchables |
| official/creative/sketch | 맞음 | "2-3 variants", "not to produce shippable code" |
| official/creative/social-media-content-calendar | 맞음 | 7. Schedule or hand off: approved만 게시, xurl for X |
| official/creative/system-atlas | 맞음 | platforms linux·macos, Prerequisites Node.js, SYSTEM.md 글 쌍둥이 |
| official/creative/tldraw-offline | 맞음 | Prerequisites: 앱 실행·문서 열림, Develop → Install Agent Skills |
| official/creative/unreal-mcp | 고침 | Operating Loop 6 "MCP edits are not reliably undoable" - 되돌리기 어려움 빠짐 |
| official/data-science/jupyter-notebook | 고침 | Starting JupyterLab "Token/password disabled for local agent access" - 안전장치 끔 빠짐 |
| official/devops/actual-setup | 맞음 | Prerequisites: Relay ac_ key, Local daemon, device authorization은 사람이 |
| official/devops/docker-management | 맞음 | Prerequisites Docker Engine, "down -v (DESTROYS DATA)" 경고 반영 |
| official/devops/hermes-s6-container-supervision | 맞음 | platforms linux, environments s6, When to use |
| official/devops/inference-sh-cli | 고침 | running-apps.md "quota exceeded / Out of credits", Local File Uploads "automatically uploads local files" - 크레딧·파일 올림 빠짐 |

## 2묶음 (`ko-2.json`, 48개)

| 스킬 | 판정 | 근거 |
| --- | --- | --- |
| official/devops/pinggy-tunnel | 맞음 | "Free tier: 60-minute tunnels, no signup", Prerequisites의 ssh, Pitfalls "reachable by anyone with the URL". 참고: 원문 명령은 접속 상대 확인(StrictHostKeyChecking)을 끈다 |
| official/devops/setup-wizard-generator | 맞음 | Prerequisites "`bash`; `gh` CLI only if stages write GitHub secrets", platforms linux·macos |
| official/devops/watchers | 맞음 | "First run records a baseline", GITHUB_TOKEN은 "to avoid the 60 req/hr anonymous rate limit"(선택) |
| official/dogfood/adversarial-ux-test | 맞음 | Step 2 "Navigate to the app using browser tools", Step 4 Pragmatism Filter |
| official/email/agentmail | 맞음 | "npm install -g agentmail-cli", AGENTMAIL_API_KEY optional + signup.md 자체 가입, "not a user's existing IMAP/SMTP mailbox" |
| official/finance/3-statement-model | 고침 | Environment "Recalculate before delivery: recalc.py" — recalc.py는 LibreOffice가 없으면 오류로 끝남. needs에 빠져 있었음 |
| official/finance/comps-analysis | 고침 | Environment "Recalculate before delivery: recalc.py"(LibreOffice 필요). 나머지는 "NEVER use web search as a primary data source"와 일치 |
| official/finance/dcf-model | 고침 | "Formula Recalculation (MANDATORY)… Recalculate all formulas in all sheets using LibreOffice". needs에 빠져 있었음 |
| official/finance/excel-author | 고침 | "Recalculating before delivery: Run LibreOffice or a dedicated recalc step"(scripts/recalc.py도 LibreOffice 사용). needs에 빠져 있었음 |
| official/finance/lbo-model | 고침 | VERIFICATION CHECKLIST "recalc.py model.xlsx — Must return success"(LibreOffice 필요). 틀 설명은 TEMPLATE REQUIREMENT와 일치 |
| official/finance/merger-model | 고침 | Environment "Recalculate before delivery: recalc.py"(LibreOffice 필요). does는 Step 4·6과 일치 |
| official/finance/polymarket | 맞음 | "All endpoints are read-only and require zero authentication", Limitations "does not support placing trades" |
| official/finance/pptx-author | 맞음 | Setup(python-pptx 자동 준비), "Every number traces to the model", "No external sends" |
| official/finance/stocks | 맞음 | "Python stdlib only — no API key", ALPHA_VANTAGE_KEY 선택·무료, "read-only — no order placement" |
| official/gaming/minecraft-modpack-server | 고침 | "4. Accept EULA (eula=true)", "7. Open Firewall: sudo ufw allow 25565/tcp", "sudo apt install" — 약관 동의·방화벽 열기·관리자 권한이 빠져 있었음 |
| official/gaming/pokemon-player | 고침 | "3. Set up live dashboard… SSH reverse tunnel via localhost.run" — 구경 화면이 공개 주소로 열리는 점이 빠져 있었음. ROM은 "NEVER download or provide" 일치 |
| official/health/fitness-nutrition | 맞음 | prerequisites commands curl·python, USDA_API_KEY optional("DEMO_KEY works without signup") |
| official/health/neuroskill-bci | 맞음 | Prerequisites(Node.js 20+, NeuroSkill 앱, Muse/OpenBCI), "Research Use Only… Never use for clinical diagnosis" |
| official/mcp/fastmcp | 맞음 | prerequisites python, "pip install fastmcp", Workflow 2·5·7(틀·시험·배포 준비) |
| official/mcp/mcp-oauth-remote-gateway | 맞음 | When to Use 1~3(원격 게이트웨이, DCR 미지원 GitHub 제외), 6·8절(주소 붙여넣기, 토큰 파일 기록) |
| official/mcp/mcporter | 맞음 | "Requires Node.js… No install needed (runs via npx)", Auth and Config "OAuth login for a server" |
| official/media/gif-search | 맞음 | prerequisites env TENOR_API_KEY, commands curl·jq, "Get a free API key at developers.google.com/tenor" |
| official/media/songsee | 맞음 | "Requires Go… go install", "Optional: ffmpeg for formats beyond WAV/MP3" |
| official/mlops/accelerate | 맞음 | "simplifies distributed training to 4 lines of code", Hardware requirements(CPU도 동작) |
| official/mlops/chroma | 맞음 | "local/self-hosted vector database", Embedding functions(기본은 열쇠 없음, OpenAI는 api_key) |
| official/mlops/evaluation/evaluating-llms-harness | 고침 | "Issue: HumanEval not executing code… --confirm_run_unsafe_code" — 코드 시험이 인공지능이 만든 코드를 실행한다는 점이 빠져 있었음 |
| official/mlops/faiss | 맞음 | "Pure vector similarity (no metadata filtering needed)", platforms linux·macos, GPU 10-100× faster |
| official/mlops/flash-attention | 맞음 | "2-4x speedup", Hardware requirements(NVIDIA GPU, PyTorch 2.2+), "Not supported: CPU inference" |
| official/mlops/inference/llama-cpp | 맞음 | "brew install llama.cpp", Model Discovery workflow, Choosing a quant |
| official/mlops/inference/serving-llms-vllm | 맞음 | "OpenAI-compatible server", Hardware requirements(A10 24GB 이상), platforms linux·macos |
| official/mlops/lambda-labs | 맞음 | Account setup 1~4(계정·결제·API key·SSH key), "Pay-per-minute", "No auto-stop, manually terminate" |
| official/mlops/modal | 맞음 | "modal setup # Opens browser for authentication", "pay-per-second GPU pricing", Web endpoints |
| official/mlops/models/segment-anything-model | 맞음 | Prompt types(점·상자), Automatic mask generation, "ViT-H … 2.4GB" |
| official/mlops/nemo-curator | 맞음 | Stage 2 Deduplication, Stage 3 PII redaction, "uv pip install nemo-curator[text-cuda12] / text-cpu" |
| official/mlops/obliteratus | 맞음 | "Remove refusal behaviors (guardrails)… without retraining", "pulls in ~5-10GB of dependencies", VRAM Requirements |
| official/mlops/peft | 맞음 | "training <1% of parameters", "consumer GPUs", Multi-adapter serving |
| official/mlops/pytorch-fsdp | 맞음 | description "Fully sharded data-parallel training", "generated from official documentation", platforms linux·macos |
| official/mlops/pytorch-lightning | 맞음 | "Trainer handles: … Checkpointing, Logging, Distributed training", Hardware requirements "CPU: Works" |
| official/mlops/research/dspy | 맞음 | LM Provider Configuration(Claude·OpenAI는 api_key, Ollama는 로컬), Optimizers |
| official/mlops/saelens | 맞음 | "decomposing polysemantic activations into sparse, interpretable features", Feature Steering, "pip install sae-lens" |
| official/mlops/simpo | 맞음 | "reference-free… without needing a reference model", Hardware "7B model: 1× A100 40GB" |
| official/mlops/slime | 맞음 | "Recommended: Docker… --gpus all", 예시 "--actor-num-gpus-per-node 8", platforms linux·macos |
| official/mlops/tensorrt-llm | 맞음 | platforms [linux], "Docker (recommended)", "Use llama.cpp instead when: Apple Silicon" |
| official/mlops/torchtitan | 맞음 | "pretraining… from scratch", "Download tokenizer… --hf_token", "512 GPUs" |
| official/mlops/training/axolotl | 맞음 | "YAML configs… LoRA/QLoRA, DPO/KTO/ORPO/GRPO", "generated from official documentation" |
| official/mlops/training/unsloth | 맞음 | description "2-5x faster LoRA/QLoRA fine-tuning, less VRAM", "generated from official documentation" |
| official/payments/stripe-link-cli | 맞음 | "Every spend is gated by an in-app approval… cannot self-approve", "US-only", Prerequisites(Node.js 20+, 계정은 첫 실행 때) |
| official/payments/stripe-projects | 맞음 | Prerequisites(Stripe CLI·plugin·계정), "Tier prompts… are real charges", "Removing a service does NOT always destroy the underlying resource" |

## 3묶음 (`ko-3.json`, 47개)

| 스킬 | 판정 | 근거 |
| --- | --- | --- |
| official/productivity/box | 고침 | Content handling policy: "Box AI must be enabled, consumes AI units" 가 needs에 없었음 |
| official/productivity/canvas | 맞음 | "Read-only access", prerequisites env_vars CANVAS_API_TOKEN·CANVAS_BASE_URL |
| official/productivity/decision-questionnaire | 맞음 | "Interview the Send, Not the Subject", "most-important-first", 준비물 없음 |
| official/productivity/google-workspace | 맞음 | Step 2 "Google Cloud OAuth client", Rules 1 "without confirming with the user first" |
| official/productivity/here-now | 맞음 | "anonymous site that expires in 24 hours", commands curl·file·jq, platforms macos·linux |
| official/productivity/live-dashboard | 맞음 | Prerequisites "At least one source connector", "cronjob for the recurring tick" |
| official/productivity/memento-flashcards | 맞음 | "No external API keys are required", Optional dependency youtube-transcript-api |
| official/productivity/property-listings | 맞음 | "presentation recipe, not a listing search service or an investment valuation" |
| official/productivity/shop | 맞음 | Checkout "confirm with the user", Sign in "Search works signed-out", commands curl·node |
| official/productivity/siyuan | 맞음 | "search, read, create, update, and delete", SIYUAN_TOKEN, commands curl·jq |
| official/productivity/telephony | 고침 | Decision tree 2 Bland.ai "no need to first buy/import a number" 인데 Twilio를 무조건 필수로 적음. Vapi는 "valid imported number" 필요 |
| official/research/bioinformatics | 맞음 | "Gateway to 400+", "Both repos assume bioinformatics tools are installed" |
| official/research/blogwatcher | 맞음 | prerequisites commands blogwatcher-cli, "read/unread article management" |
| official/research/darwinian-evolver | 맞음 | "a typical run is 50–500 LLM calls", Prerequisites Python ≥3.11·git·uv·열쇠 셋 중 하나 |
| official/research/domain-intel | 맞음 | "Zero dependencies. Zero API keys.", Available commands 표 |
| official/research/drug-discovery | 맞음 | "All APIs are free, public, require no authentication", commands curl·python |
| official/research/gitnexus-explorer | 고침 | Step 6 "anyone with the link can explore the graph", Step 3 "rm -rf .claude/" 가 빠져 있었음 |
| official/research/llm-wiki | 맞음 | "just a directory of markdown files", Ingest·Query·Lint |
| official/research/osint-investigation | 맞음 | "Most sources work with no API key", "API keys raise rate limits" |
| official/research/parallel-cli | 맞음 | "paid service with a free tier", Authentication login 또는 PARALLEL_API_KEY |
| official/research/qmd | 맞음 | "Node.js >= 22 (required)", "SQLite ... (macOS only)", "~2GB total" |
| official/research/research-paper-writing | 맞음 | "NeurIPS, ICML, ICLR...", Step 0.6 "API costs", Step 1.3 Verify Every Citation |
| official/research/rss-feeds | 맞음 | "Prerequisites: None", "does not fetch full article bodies" |
| official/research/scrapling | 맞음 | "comply with local/international data scraping laws", "scrapling install" |
| official/security/1password | 맞음 | Requirements: account, op, "desktop app integration (you approve access in the app)", tmux |
| official/security/godmode | 맞음 | "Bypass safety filters", "ULTRAPLINIAN costs money", config.yaml에 system_prompt 기록 |
| official/security/oss-forensics | 고침 | API Rate Limiting: "Unauthenticated requests: 60/hour (unusable for investigations)", "Always authenticate" 인데 열쇠를 덤으로만 적음 |
| official/security/sherlock | 맞음 | "400+ social networks", prerequisites commands sherlock |
| official/security/unbroker | 고침 | Autonomy contract: "Never pause before individual submissions" (기본 autonomy=full), "Blind opt-out is the DEFAULT" 가 빠져 있었음 |
| official/security/web-pentest | 맞음 | Hard Guardrails 1 Authorization gate, 5 "Destructive payloads need approval", platforms linux·macos |
| official/smart-home/openhue | 맞음 | "pressing the button on your Hue Bridge", "same local network" |
| official/social-media/reddit-reading | 맞음 | "does not post, vote, or log in", "~1 request / minute / IP", Optional upgrade |
| official/software-development/ast-grep | 맞음 | "across 25 languages", install.sh·install.ps1, replace는 dry-run 기본 |
| official/software-development/code-wiki | 맞음 | "No env vars required", "git on PATH", 기본 출력은 저장소 밖 |
| official/software-development/grill-me | 맞음 | "Prerequisites: None", Frontier Rounds "each question carrying your recommended answer" |
| official/software-development/hermes-agent-skill-authoring | 맞음 | "In-repo (this skill is about this case)", "Bundled vs Optional" |
| official/software-development/inspecting-hermes-desktop-dom | 맞음 | The port: "packaged builds — always" 닫힘, "This does not replace looking at it" |
| official/software-development/node-inspect-debugger | 맞음 | "node inspect — built-in, zero install", Attaching to a Running Process |
| official/software-development/pr-lens | 고침 | 4b Canvas push: "publishes ... to the third-party service prlens.dev", view link "no login" 이 빠져 있었음 |
| official/software-development/python-debugpy | 맞음 | platforms linux·macos, Pattern C "debugpy preinstalled", Recipe 4 Post-mortem |
| official/software-development/rest-graphql-debug | 맞음 | Layered Debug Flow 1~6, terminal로 curl |
| official/software-development/subagent-driven-development | 맞음 | "Fresh subagent per task + two-stage review", Cost trade-off |
| official/web-development/cloudflare-temporary-deploy | 맞음 | "valid for 60 minutes", "No Cloudflare credentials present", "accepts Cloudflare's Terms of Service" |
| official/web-development/har-derived-api-client | 맞음 | "does NOT bypass auth, solve CAPTCHAs", Prerequisites Playwright + browser binary |
| official/web-development/page-agent | 맞음 | Prerequisites Node 22.13+, OpenAI-compatible endpoint, Path 1 demo "for evaluation only" |
| official/web-development/publish-site | 고침 | Rung 1 "gh repo create <name> --public --source . --push": 사이트뿐 아니라 코드 저장소도 공개됨 |
| official/web-development/scrollcraft | 고침 | Step 3: 사진은 "User-supplied ... no key, no spend"·image_generate가 먼저이고 kie.ai는 "Optional upstream path". Pitfalls: Node 스크립트와 "full ffmpeg build" 필요 |

## 4묶음 (`ko-4.json`, 43개)

| 스킬 | 판정 | 근거 |
| --- | --- | --- |
| bundled/apple-notes | 맞음 | Prerequisites: macOS, `memo` 설치, "Grant Automation access to Notes.app" |
| bundled/apple-reminders | 맞음 | Prerequisites: macOS, `remindctl` 설치, "Grant Reminders permission" |
| bundled/findmy | 맞음 | Prerequisites: iCloud 로그인, "Screen Recording permission"; peekaboo는 "Optional" |
| bundled/imessage | 맞음 | Prerequisites: `imsg`, "Messages.app signed in", Full Disk Access·Automation |
| bundled/claude-code | 고침 | Prerequisites "browser OAuth for Pro/Max ... API key billing", Cost & Performance Tips(`--max-budget-usd`) — 돈이 든다는 말이 빠짐 |
| bundled/codex | 맞음 | Prerequisites: "`OPENAI_API_KEY` or Codex OAuth", "Must run inside a git repository" |
| bundled/computer-use | 맞음 | "do NOT move the user's cursor"; Safety "Never click ... password prompts, payment UI"; Failure modes `cua-driver not installed` |
| bundled/hermes-agent | 맞음 | description "Use, configure, theme, extend, and orchestrate"; Spawning Additional Hermes Instances |
| bundled/architecture-diagram | 맞음 | "No external tools, no API keys ... open it in a browser" |
| bundled/ascii-video | 맞음 | Stack: Python 3.10+, NumPy, ffmpeg (Pillow는 Python 꾸러미라 판단에 영향 없음) |
| bundled/baoyu-infographic | 맞음 | "21 layouts x 21 styles"; Step 6 "Use the `image_generate` tool" |
| bundled/claude-design | 맞음 | "Design one-off HTML artifacts"; Variation Rules, Verification |
| bundled/humanizer | 맞음 | "strip AI-isms and add real voice"; Voice Calibration |
| bundled/manim-video | 맞음 | Prerequisites: "Python 3.10+, Manim ... LaTeX ... and ffmpeg" |
| bundled/p5js | 맞음 | Stack: "Headless: Puppeteer + Node.js (optional) ... MP4 via ffmpeg" |
| bundled/popular-web-designs | 맞음 | "54 real-world design systems ... exact CSS values" |
| bundled/songwriting-and-ai-music | 맞음 | "Songwriting craft and Suno AI music prompts"; 소리 생성은 Suno에서 직접 |
| bundled/sdlc-review | 맞음 | Quick Reference(Approve/Request changes/Escalate); `requires_toolsets: [kanban]` |
| bundled/email-inbox-triage | 맞음 | "Default to read + draft, not send/delete"; "hosted Gmail/Outlook, `himalaya`" |
| bundled/himalaya | 맞음 | Prerequisites: CLI 설치, config.toml, "IMAP/SMTP credentials configured" |
| bundled/youtube-content | 맞음 | Setup: `youtube` extra(youtube_transcript_api); Error Handling "Transcript disabled" |
| bundled/obsidian | 맞음 | Vault path: `OBSIDIAN_VAULT_PATH`, 없으면 기본 위치 사용 |
| bundled/document-to-action-items | 맞음 | "Extraction is not legal advice"; "Extract with provenance" |
| bundled/maps | 맞음 | "zero dependencies (Python stdlib only), no API key required" |
| bundled/meeting-action-items | 맞음 | "begins once notes/transcript content is available"; "drafting is not sending" |
| bundled/microsoft-office | 맞음 | "Office itself is never needed ... does not open legacy binary formats"; "Optional: LibreOffice" |
| bundled/pdf | 고침 | references/ocr-extraction.md: 찍힌 글자 읽기는 "marker-pdf (~3-5GB)"만 가능, pymupdf는 안 됨 — 준비물 빠짐 |
| bundled/product-price-monitor | 맞음 | "`web_extract` or `browser_exec`"; "recurring check runs as a `cronjob` tick" |
| bundled/teams-meeting-pipeline | 고침 | Prerequisites "`teams-pipeline` catalog plugin ... opt-in and not installed by default"; Subscription management `--notification-url https://<your-public-host>` — 둘 다 빠짐 |
| bundled/weekly-review-planning | 맞음 | Procedure 2~3: calendar connector, task inbox, notes; "Default to recommendations/drafts" |
| bundled/arxiv | 맞음 | "No API key, no dependencies — just curl"; Search Query Syntax(`au:`, `cat:`, `id_list`) |
| bundled/competitor-news-monitor | 맞음 | "report only material, new developments with primary-source evidence"; `cronjob` tick |
| bundled/grounded-citations | 맞음 | "inline numbered citation and a `Sources:` list"; `[unverified]`; Prerequisites "None beyond the standard toolset" |
| bundled/xurl | 고침 | Notes "Cost: X API access is typically paid"; Troubleshooting `CreditsDepleted` "Buy credits (min $5)" — 돈이 든다는 말이 빠짐 |
| bundled/codebase-inspection | 맞음 | `prerequisites: commands: [pygount]`; "LOC, languages, ratios" |
| bundled/dogfood | 맞음 | Prerequisites: "`browser` toolset must be enabled", "A target URL" |
| bundled/github | 맞음 | "GitHub via gh CLI: PRs, issues, reviews"; Preflight `gh auth status` |
| bundled/requesting-code-review | 맞음 | "Static scans ... independent reviewer subagent, and an auto-fix loop"; git diff 기반 |
| bundled/simplify-code | 맞음 | "four focused reviewers"; "cleanup pass, not a bug hunt"; "costs four subagents' worth of tokens" |
| bundled/spike | 맞음 | "Throwaway experiments to validate an idea before build"; comparison spikes |
| bundled/systematic-debugging | 맞음 | "NO FIXES WITHOUT ROOT CAUSE INVESTIGATION FIRST"; The Four Phases |
| bundled/test-driven-development | 맞음 | Red-Green-Refactor Cycle; "Watch It Fail" |
| bundled/blocked-page-recovery | 맞음 | The ladder: Wayback Machine, archive.today, "Jina Reader — only if JINA_API_KEY is set" |
