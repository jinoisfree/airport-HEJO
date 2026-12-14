"""현재 대화 원문은 finance_chat 한 곳에만 두고 전환 때 보관함과 교환한다."""

import secrets


def _new(owner):
    topic_id = secrets.token_hex(16)
    owner["topics"][topic_id] = dict(completed=False)
    owner["selected"] = topic_id


def initialize(state):
    chat = state.setdefault("finance_chat", dict(profile="", revision=0, pairs=[], requests={}))
    if "finance_topics" not in state:
        profiles = {}
        if chat["profile"]:
            profiles[chat["profile"]] = owner = dict(topics={})
            _new(owner)
        state["finance_topics"] = dict(version=1, ledger_id=secrets.token_hex(16), profiles=profiles)
    return chat


def _owner(state):
    return state["finance_topics"]["profiles"][state["finance_chat"]["profile"]]


def _archive(state):
    owner = _owner(state)
    chat = state["finance_chat"]
    owner["topics"][owner["selected"]].update(pairs=chat.pop("pairs"), requests=chat.pop("requests"))


def _restore(state, owner):
    topic = owner["topics"][owner["selected"]]
    state["finance_chat"].update(pairs=topic.pop("pairs"), requests=topic.pop("requests"))


def assign(state, profile):
    chat = initialize(state)
    if profile == chat["profile"]:
        return
    if chat["profile"]:
        _archive(state)
    chat.update(profile=profile, revision=chat["revision"] + 1, pairs=[], requests={})
    if profile:
        profiles = state["finance_topics"]["profiles"]
        if profile in profiles:
            _restore(state, profiles[profile])
        else:
            profiles[profile] = owner = dict(topics={})
            _new(owner)


def change(state, action, topic_id=None):
    chat = state["finance_chat"]
    owner = _owner(state)
    if action == "chat_new":
        _archive(state)
        _new(owner)
        chat.update(pairs=[], requests={})
    elif action == "chat_select":
        if topic_id not in owner["topics"]:
            raise ValueError
        if topic_id != owner["selected"]:
            _archive(state)
            owner["selected"] = topic_id
            _restore(state, owner)
    elif action in ("chat_complete", "chat_reopen"):
        require_selected(state, topic_id)
        owner["topics"][topic_id]["completed"] = action == "chat_complete"
    else:
        raise ValueError
    chat["revision"] += 1


def require_selected(state, topic_id, *, open_only=False):
    if not state["finance_chat"]["profile"]:
        raise ValueError
    owner = _owner(state)
    selected = owner["selected"]
    if topic_id is not None and selected != topic_id:
        raise ValueError
    if open_only and owner["topics"][selected]["completed"]:
        raise ValueError


def rows(state):
    owner = _owner(state)
    result = []
    for topic_id, topic in reversed(owner["topics"].items()):
        selected = topic_id == owner["selected"]
        pairs = (state["finance_chat"] if selected else topic)["pairs"]
        result.append(dict(type="chat_topic", topic_id=topic_id,
                           title=" ".join(pairs[0]["user"].split())[:48] if pairs else "새 금융 대화",
                           preview=" ".join(pairs[-1]["assistant"].split())[:96] if pairs else "",
                           selected=str(selected).lower(), completed=str(topic["completed"]).lower()))
    return result
