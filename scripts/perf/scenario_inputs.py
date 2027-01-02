"""One synthetic T19 round. Relative times are stimuli, never observation times.

Request names are scoped to a scene. Paths are relative to PluginClient.
Page and hub labels are local response labels, not additional SSE event types.
Markers describe expected content, not guaranteed redraws or AX identifiers.
No transport, real cursors, polling cadence, or application bootstrap here.
"""
from copy import deepcopy
import json
import perfkit


def _scene(name, position, source, topics, messages):
    start = position * 40000
    topic = topics[0]["id"]
    requests = {}
    steps = []

    def register(key, method, path, **fields):
        if key in requests:
            raise ValueError(f"{name}: duplicate request {key}")
        requests[key] = dict(method=method, path=path, **fields)

    def add(at, event, request, target, data, view, **marker):
        if request is not None and request not in requests:
            raise ValueError(f"{name}: unregistered request {request}")
        key = f"{name}/{len(steps)}"
        steps.append(dict(id=key, at_ms=at, event=event, request=request, topic=target,
                          data=data, marker=dict(source=key, view=view, **marker)))

    register("events", "GET", "/events")
    # Before starting the clock, exhaust the project cursor. The first step
    # below displays the cached first response, without a second request.
    setup = []
    for i, page in enumerate(source["topics"]):
        key = f"topics-{i}" if i else "topics"
        query = dict(limit=30, filter="all", include_archived="false")
        if i:
            query["after"] = setup[-1]["response"]["page"]["after"]
        register(key, "GET", "/projects/P/topics", query=query)
        setup.append(dict(request=key, response=page))
    add(0, "topics.page", "topics", topic, source["topics"][0],
        "CenterView", text=topics[0]["title"])

    # PageLoader.messages starts at the newest page. Repartition the fixed
    # ascending fragments from the tail. The before tokens are memory-only.
    end = len(messages)
    for i in range(14 if name == "scroll" else 1):
        key = f"above-{i}" if i else "latest"
        query = {"limit": 30}
        if i:
            query["before"] = str(end)
        register(key, "GET", f"/topics/{topic}/messages", query=query)
        first = max(0, end-30)
        items = messages[first:end]
        add(i*2000, "messages.page", key, topic,
            dict(items=items, before=str(first) if first else None),
            "ChatView", message_id=items[0]["id"], text=items[0]["text"])
        end = first

    if name == "typing":
        for i, (key, text) in enumerate(zip("gks", ("ㅎ", "하", "한")), 1):
            add(i*1000, "ime.marked", None, topic, dict(key=key),
                "ComposerTextView", text=text, marked=True)
        add(4000, "ime.commit", None, topic, dict(text="한"),
            "ComposerTextView", text="한", marked=False)
    elif name == "stream":
        message = source["stream_start"]
        add(0, "message.created", "events", topic,
            dict(topic_id=topic, message=message, deliveries=[]),
            "ChatView", message_id=message["id"], utf8_bytes=0)
        length = 0
        for chunk in source["stream"]:
            delta = chunk["data"]
            length += len(delta["text"].encode())
            add(chunk["at_ms"], chunk["event"], "events", topic, delta,
                "ChatView", message_id=message["id"], utf8_bytes=length)
    elif name == "switch":
        for i, selected in enumerate((topics[1], topics[0]), 1):
            target = selected["id"]
            key = f"select-{i}"
            register(key, "GET", f"/topics/{target}/messages", query=dict(limit=30))
            add(i*6000, "topic.select", key, target,
                dict(items=[] if target != topic else messages[-30:]),
                "CenterView", selected=target, text=selected["title"])
    elif name == "monitors":
        register("hub", "POST", "/studio/jobs", body=dict(command="hub_list"))
        add(1000, "hub.list", "hub", None, source["hub"], "HubWall",
            names=[item["name"] for item in source["hub"]["items"]])
        for i, link in enumerate(source["links"]):
            key = f"detail-{i}"
            body = dict(command="hub_detail", server_id=link["server_id"], agent_id=link["agent_id"])
            register(key, "POST", "/studio/jobs", body=body)
            text = f"연습 {link['job_id']}"
            line = dict(kind="text", text=text, masked=False, truncated=False)
            add(2000+i*100, "hub.detail", key, link["topic_id"],
                dict(state="connected", questions=[], timeline=[line]),
                "HubWall", item=link["server_id"]+"/"+link["agent_id"], text=text)
            steps[-1]["job"] = link["job_id"]

    # CenterView renders the updated title. Keep this row visible even when
    # the window loses focus. Visibility must be established separately.
    changed = dict(topics[0], title="표식 1")
    add(15050, "topic.updated", "events", topic,
        dict(topic=changed, reason="renamed", previous_status=changed["status"], takeoff=False),
        "CenterView", text=changed["title"])
    steps.sort(key=lambda step: step["at_ms"])
    return dict(scene=name, start_ms=start, end_ms=start+30000, foreground=name != "background",
                occluded=False, requests=requests, setup=setup, steps=steps)


def build(raw):
    """Use perfkit's pinned conversion. Each scene starts from the same snapshot."""
    source = perfkit.convert(raw)
    topics = source["topics"][0]["items"]
    messages = [item for page in source["messages"] for item in page["items"]]
    return [deepcopy(_scene(name, i, source, topics, messages)) for i, name in enumerate(perfkit.SCENES)]


def _match(actual, expected, path):
    if type(actual) is not type(expected):
        raise ValueError(f"{path}: type")
    if isinstance(expected, dict):
        if actual.keys() != expected.keys():
            raise ValueError(f"{path}: missing or unregistered field")
        for key in expected:
            _match(actual[key], expected[key], f"{path}.{key}")
    elif isinstance(expected, list):
        if len(actual) != len(expected):
            raise ValueError(f"{path}: count")
        for i, item in enumerate(expected):
            _match(actual[i], item, f"{path}[{i}]")
    elif actual != expected:
        raise ValueError(f"{path}: unexpected value")


def check(table, raw):
    """Compare an in-memory candidate to a fresh fixed schedule, including exact types."""
    _match(table, build(raw), "scenes")
    ids = json.loads(raw)["topics"]
    for scene in table:
        pages = scene["setup"]
        actual = [t["id"] for p in pages for t in p["response"]["items"]]
        if actual != ids or len(set(actual)) != 120:
            raise ValueError("topic coverage")
        after = None
        for i, page in enumerate(pages):
            query = scene["requests"][page["request"]]["query"]
            if query.get("after") != after or (i and after is None):
                raise ValueError("topic cursor")
            after = page["response"]["page"]["after"]
        if after is not None:
            raise ValueError("unfinished topics")


def _digest(value):
    return perfkit.digest(json.dumps(value, sort_keys=True, allow_nan=False).encode())


def observed(scene, row, round_index):
    """One row-local call per registered name, including a single SSE subscription.

    Every stimulus needs its own observation. Shared paint times are allowed
    only with explicit per-step evidence, never by filling in missing deltas.
    """
    evidence = row["scenario"]
    for key, expected in (("round",round_index), ("index",row["index"]),
                          ("scene",row["scene"]), ("commit",row["commit"])):
        _match(evidence[key], expected, key)
    _match(evidence["setup"], [_digest(p) for p in scene["setup"]], "setup")
    calls = evidence["calls"]
    if type(calls) is not list or len(calls) != len(scene["requests"]) or any(
            type(pair) is not list or len(pair) != 2 for pair in calls):
        raise ValueError("calls")
    _match(dict(calls), scene["requests"], "calls")
    steps = evidence["steps"]
    if not isinstance(steps, list) or len(steps) != len(scene["steps"]):
        raise ValueError("steps")
    timings = {}
    # The title of a topic and the selection can paint independently.
    chains = {"messages.page":"scroll", "message.created":"reply", "message.delta":"reply",
              "ime.marked":"composer", "ime.commit":"composer",
              "topic.select":"selection"}
    last_visible = {}
    for step, actual in zip(scene["steps"], steps):
        at = row["start"] + step["at_ms"]
        visible = actual["visible"]
        if not perfkit.count(visible) or not at <= visible <= row["end"]:
            raise ValueError("visibility")
        expected = dict(id=step["id"], event=step["event"], request=step["request"],
                        topic=step["topic"], job=step.get("job"), marker=step["marker"],
                        payload=_digest(step["data"]), at=at, visible=visible)
        _match(actual, expected, step["id"])
        chain = chains.get(step["event"])
        if step["event"] in ("topics.page", "topic.updated"):
            chain = ("title", step["topic"])
        if chain:
            if visible < last_visible.get(chain, row["start"]):
                raise ValueError("display order")
            last_visible[chain] = visible
        timings.setdefault(step["event"], []).append([at,visible])
    _match(row["events"], {"mark":timings["topic.updated"][0]}, "events")
    if row["scene"] == "typing":
        _match(row["keys"], {"compose":timings["ime.marked"][0], "commit":timings["ime.commit"][0]}, "keys")
    return len(steps)
